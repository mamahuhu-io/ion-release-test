using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;

namespace Ion.Platform;

// Stores ciphertext only. This class deliberately has no password/key API.
// Hold this object for the lifetime of the owning vault service. The service
// must validate AEAD and the business payload before calling Write/Restore.
[SupportedOSPlatform("windows")]
public sealed class SSHVaultFile : IDisposable
{
    readonly string directory;
    readonly string primary;
    readonly FileStream mutex;
    readonly Action<byte[]> validate;
    byte[]? observed;
    bool loaded;
    bool disposed;
    public string Path => primary;

    public SSHVaultFile(string appDataDirectory) : this(appDataDirectory, "vault.json", bytes => SSHVaultCrypto.Decode(bytes)) { }
    internal SSHVaultFile(string appDataDirectory, string name, Action<byte[]> validate)
    {
        this.validate = validate;
        if (System.IO.Path.GetFileName(name) != name) throw new ArgumentException("Invalid protected file name.");
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        if (!System.IO.Path.IsPathFullyQualified(appDataDirectory)) throw new ArgumentException("An absolute data directory is required.");
        directory = System.IO.Path.Combine(System.IO.Path.GetFullPath(appDataDirectory), "ssh-vault");
        primary = System.IO.Path.Combine(directory, name);
        RejectReparse(directory);
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(true, false);
        var user = WindowsIdentity.GetCurrent().User ?? throw new UnauthorizedAccessException("Missing user identity.");
        foreach (var sid in new[] { user, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
            security.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        var info = new DirectoryInfo(directory);
        if (info.Exists) info.SetAccessControl(security); else info.Create(security);
        RejectReparse(directory);
        string lockPath = System.IO.Path.Combine(directory, name == "vault.json" ? "vault.lock" : name + ".lock");
        RejectReparse(lockPath);
        mutex = new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        try { RejectHardLink(mutex.SafeFileHandle); ProtectFile(lockPath); }
        catch { mutex.Dispose(); throw; }
    }

    static void RejectReparse(string path)
    {
        for (string? current = path; current != null; current = System.IO.Path.GetDirectoryName(current))
        {
            // GetAttributes also detects dangling reparse entries; do not use
            // File.Exists as a safety guard (it follows links and hides errors).
            try
            {
                if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("Vault paths cannot contain reparse points.");
            }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
        }
    }
    [StructLayout(LayoutKind.Sequential)]
    struct FileInformation
    {
        public uint Attributes, CreationLow, CreationHigh, AccessLow, AccessHigh, WriteLow, WriteHigh;
        public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInformation information);
    static void RejectHardLink(SafeFileHandle handle)
    {
        if (!GetFileInformationByHandle(handle, out var info)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        if (info.Links != 1) throw new IOException("Vault files cannot have multiple hard links.");
    }
    static void ProtectFile(string path)
    {
        RejectReparse(path);
        var security = new FileSecurity(); security.SetAccessRuleProtection(true, false);
        var user = WindowsIdentity.GetCurrent().User ?? throw new UnauthorizedAccessException();
        foreach (var sid in new[] { user, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
            security.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl, AccessControlType.Allow));
        new FileInfo(path).SetAccessControl(security);
    }
    byte[]? ReadCurrent()
    {
        RejectReparse(primary);
        try
        {
            using var stream = new FileStream(primary, FileMode.Open, FileAccess.Read, FileShare.Read);
            RejectHardLink(stream.SafeFileHandle);
            if (stream.Length > SSHVaultCrypto.MaximumEnvelopeBytes) throw new InvalidDataException("Vault exceeds 32 MiB.");
            using var output = new MemoryStream(); stream.CopyTo(output);
            if (output.Length > SSHVaultCrypto.MaximumEnvelopeBytes) throw new InvalidDataException("Vault exceeds 32 MiB.");
            return output.ToArray();
        }
        catch (FileNotFoundException) { return null; }
    }
    public byte[]? Read()
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        byte[]? bytes = ReadCurrent();
        // Refuse future/malformed envelopes without changing any original bytes.
        if (bytes != null) { validate(bytes); ProtectFile(primary); }
        observed = bytes?.ToArray(); loaded = true;
        return bytes;
    }
    internal byte[]? ReadUnchanged()
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        if (!loaded) throw new InvalidOperationException("Read before writing the vault.");
        byte[]? current = ReadCurrent();
        if ((current == null) != (observed == null) || current != null && !CryptographicOperations.FixedTimeEquals(current, observed!))
            throw new IOException("Protected data changed on disk; reopen before editing.");
        return current;
    }
    public void Write(ReadOnlySpan<byte> encryptedEnvelope)
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        if (!loaded) throw new InvalidOperationException("Read before writing the vault.");
        validate(encryptedEnvelope.ToArray());
        byte[]? current = ReadUnchanged();
        string temp = System.IO.Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            { ProtectFile(temp); stream.Write(encryptedEnvelope); stream.Flush(true); }
            RejectReparse(primary);
            if (current != null)
            {
                // Each replace preserves its previous ciphertext; never overwrite
                // a fixed .bak that could hide the last usable pre-restore vault.
                string backup = System.IO.Path.Combine(directory, System.IO.Path.GetFileNameWithoutExtension(primary) + "-" + Guid.NewGuid().ToString("N") + ".bak");
                File.Replace(temp, primary, backup, false);
                ProtectFile(backup);
            }
            else File.Move(temp, primary);
            ProtectFile(primary); observed = encryptedEnvelope.ToArray();
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
    public void Dispose()
    {
        if (disposed) return;
        disposed = true; observed = null; mutex.Dispose();
    }
}
