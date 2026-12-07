using System.Security.AccessControl;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Ion.Platform;

static class VaultChecks
{
    static void Check(bool value, string name) { if (!value) throw new Exception(name); Console.WriteLine("PASS vault " + name); }
    static void Reject<T>(Action action, string name) where T : Exception
    {
        try { action(); } catch (T) { Console.WriteLine("PASS vault rejects " + name); return; }
        throw new Exception("Accepted " + name);
    }
    [DllImport("kernel32.dll", EntryPoint = "CreateHardLinkW", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool CreateHardLink(string link, string existing, IntPtr attributes);
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    static void FileChecks(SSHVaultEnvelope value, string relative)
    {
        string directory = Path.GetFullPath(relative);
        if (Directory.Exists(directory)) throw new IOException("Test directory already exists; use a fresh fixture output path.");
        Directory.CreateDirectory(directory);
        string path;
        using (var store = new SSHVaultFile(directory))
        {
            path = store.Path;
            Check(store.Read() == null, "new file is absent");
            Reject<IOException>(() => { using var duplicate = new SSHVaultFile(directory); }, "second file-store owner");
            var child = new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            child.ArgumentList.Add("--vault-lock-probe"); child.ArgumentList.Add(directory);
            using (var process = System.Diagnostics.Process.Start(child)!)
            {
                if (!process.WaitForExit(10000)) throw new IOException("Child lock probe timed out.");
                Check(process.ExitCode == 0 && process.StandardOutput.ReadToEnd().Contains("PASS child process"), "independent process cannot acquire held vault lock");
            }
            store.Write(SSHVaultCrypto.Encode(value));
            Check(store.Read()!.SequenceEqual(SSHVaultCrypto.Encode(value)), "ciphertext persisted atomically");
            store.Write(SSHVaultCrypto.Encode(value));
            Check(Directory.GetFiles(Path.GetDirectoryName(path)!, "*.bak").Length == 1, "previous ciphertext retained in unique backup");
            var acl = new FileInfo(path).GetAccessControl();
            Check(acl.AreAccessRulesProtected && acl.GetAccessRules(true, true, typeof(System.Security.Principal.SecurityIdentifier)).Count == 2, "file ACL protected with user and SYSTEM entries");
            byte[] changed = SSHVaultCrypto.Encode(value with { Id = Guid.NewGuid() });
            File.WriteAllBytes(path, changed);
            Reject<IOException>(() => store.Write(SSHVaultCrypto.Encode(value)), "external ciphertext modification");
            Check(File.ReadAllBytes(path).SequenceEqual(changed), "external ciphertext preserved");
        }
        using (var reopened = new SSHVaultFile(directory)) Check(reopened.Read() != null, "file lock released on dispose");
        string hardLink = path + ".hardlink";
        Check(CreateHardLink(hardLink, path, IntPtr.Zero), "test creates an NTFS hard link");
        using (var linked = new SSHVaultFile(directory)) Reject<IOException>(() => linked.Read(), "multiply-linked primary vault");
        File.Delete(hardLink);
        File.WriteAllText(path, "{\"version\":2}");
        using (var future = new SSHVaultFile(directory))
        {
            Reject<InvalidDataException>(() => future.Read(), "future file version");
            Reject<InvalidOperationException>(() => future.Write(SSHVaultCrypto.Encode(value)), "write after failed initial read");
            Check(File.ReadAllText(path) == "{\"version\":2}", "future file preserved byte for byte");
        }
        string junctionRoot = Path.Combine(directory, "junction-root"), target = Path.Combine(directory, "target");
        Directory.CreateDirectory(junctionRoot); Directory.CreateDirectory(target);
        string junction = Path.Combine(junctionRoot, "ssh-vault");
        // cmd's built-in mklink creates an unprivileged junction on NTFS.
        // Restrict command metacharacters in this isolated test path.
        if (directory.IndexOfAny(['&', '|', '<', '>', '%', '!', '\r', '\n', '"']) >= 0) throw new IOException("Unsafe test command path.");
        var command = new System.Diagnostics.ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe"))
        { Arguments = $"/D /C mklink /J \"{junction}\" \"{target}\"", UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        using (var process = System.Diagnostics.Process.Start(command)!)
        {
            if (!process.WaitForExit(5000)) throw new IOException("Test junction creation timed out.");
            Check(process.ExitCode == 0, "test creates an NTFS junction");
        }
        try { Reject<IOException>(() => { using var linked = new SSHVaultFile(junctionRoot); }, "junction in vault path"); }
        finally { Directory.Delete(junction); }
        // Remove only the isolated public-fixture directory created by this test.
        Directory.Delete(directory, true);
    }
    public static void Run(string fixture, string output)
    {
        var vector = JsonNode.Parse(File.ReadAllText(fixture))!;
        byte[] original = Encoding.UTF8.GetBytes(vector["envelope"]!.ToJsonString());
        var value = SSHVaultCrypto.Decode(original);
        using var passwordKey = SSHVaultCrypto.Unlock(value, (string)vector["password"]!);
        using var recoveryKey = SSHVaultCrypto.Recover(value, " \n" + ((string)vector["recovery_key"]!).ToUpperInvariant() + "\t");
        byte[] plaintext = SSHVaultCrypto.DecryptPayload(value, passwordKey);
        byte[] recovered = SSHVaultCrypto.DecryptPayload(value, recoveryKey);
        try
        {
            if (vector["plaintext"] is { } expected) Check(plaintext.SequenceEqual(Convert.FromBase64String(expected.GetValue<string>())), "exact Swift plaintext preserved");
            Check(plaintext.SequenceEqual(recovered), "independent Python / Apple fixture decrypts with password and recovery");
            Check(JsonNode.Parse(plaintext)!["catalog"]!["version"]!.GetValue<int>() == 1, "fixture plaintext is a catalog");
            Check(SSHVaultCrypto.Encode(SSHVaultCrypto.Decode(SSHVaultCrypto.Encode(value))).SequenceEqual(SSHVaultCrypto.Encode(value)), "envelope round trip");
            Reject<CryptographicException>(() => { using var wrong = SSHVaultCrypto.Unlock(value, "wrong-password"); }, "incorrect password");
            Reject<ArgumentException>(() => { using var empty = SSHVaultCrypto.Unlock(value, ""); }, "empty password");
            Reject<CryptographicException>(() => { using var wrong = SSHVaultCrypto.Recover(value, new string('0', 64)); }, "incorrect recovery");
            Reject<ArgumentException>(() => SSHVaultCrypto.Recover(value, "aa"), "short recovery");
            Reject<InvalidDataException>(() => SSHVaultCrypto.Decode(Encoding.UTF8.GetBytes("{\"version\":1,\"version\":1}")), "duplicate properties");
            Reject<InvalidDataException>(() => SSHVaultCrypto.Decode(Encoding.UTF8.GetBytes("{}")), "missing properties");
            Reject<InvalidDataException>(() => SSHVaultCrypto.Encode(value with { Iterations = 99_999 }), "unbounded KDF");
            Reject<InvalidDataException>(() => SSHVaultCrypto.Encode(value with { Version = 2 }), "future version");
            Reject<InvalidDataException>(() => SSHVaultCrypto.Decode(Encoding.UTF8.GetBytes(vector["envelope"]!.ToJsonString().Replace("\"version\":1", "\"version\":1,\"future\":true"))), "unknown envelope properties");
            foreach (string field in new[] { "passwordWrap", "recoveryWrap", "ciphertext" })
            {
                var corrupt = JsonNode.Parse(original)!; byte[] bytes = Convert.FromBase64String((string)corrupt[field]!); bytes[^1] ^= 1; corrupt[field] = Convert.ToBase64String(bytes);
                var changed = SSHVaultCrypto.Decode(Encoding.UTF8.GetBytes(corrupt.ToJsonString()));
                Reject<CryptographicException>(() =>
                {
                    if (field == "passwordWrap") { using var k = SSHVaultCrypto.Unlock(changed, (string)vector["password"]!); }
                    else if (field == "recoveryWrap") { using var k = SSHVaultCrypto.Recover(changed, (string)vector["recovery_key"]!); }
                    else SSHVaultCrypto.DecryptPayload(changed, passwordKey);
                }, "tampered " + field);
            }
            Reject<CryptographicException>(() => SSHVaultCrypto.DecryptPayload(value with { Id = Guid.NewGuid() }, passwordKey), "changed vault UUID / AAD");
            const string nextPassword = "Windows-fixture-你好-🔒-password";
            var changedPassword = SSHVaultCrypto.ChangePassword(value, passwordKey, nextPassword);
            Check(value.Ciphertext.SequenceEqual(changedPassword.Ciphertext) && value.RecoveryWrap.SequenceEqual(changedPassword.RecoveryWrap) && !value.Salt.SequenceEqual(changedPassword.Salt), "password rewrap preserves payload and recovery, rotates salt");
            using var newKey = SSHVaultCrypto.Unlock(changedPassword, nextPassword);
            Check(SSHVaultCrypto.DecryptPayload(changedPassword, newKey).SequenceEqual(plaintext), "new password decrypts original payload");
            Reject<CryptographicException>(() => { using var k = SSHVaultCrypto.Unlock(changedPassword, (string)vector["password"]!); }, "old password after rewrap");
            using var stillRecoverable = SSHVaultCrypto.Recover(changedPassword, (string)vector["recovery_key"]!);
            Check(SSHVaultCrypto.DecryptPayload(changedPassword, stillRecoverable).SequenceEqual(plaintext), "recovery survives password change");
            Reject<ArgumentException>(() => SSHVaultCrypto.Create(plaintext, "👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦"), "UTF-16 length masquerading as 12 characters");
            Reject<ArgumentException>(() => SSHVaultCrypto.Create(plaintext, new string('a', 4097)), "oversized password");
            Reject<ArgumentException>(() => SSHVaultCrypto.Create(plaintext, "invalid-surrogate-\ud800"), "invalid UTF-16 input");
            foreach (string cluster in new[] { "e\u0301", "👨‍👩‍👧‍👦", "🇨🇳" })
            {
                Reject<ArgumentException>(() => SSHVaultCrypto.Create(plaintext, string.Concat(Enumerable.Repeat(cluster, 11))), "11 grapheme clusters");
                var twelve = SSHVaultCrypto.Create(plaintext, string.Concat(Enumerable.Repeat(cluster, 12)));
                twelve.Key.Dispose(); Check(true, "12 grapheme clusters accepted");
            }
            var created = SSHVaultCrypto.Create(plaintext, nextPassword);
            using (created.Key)
            {
                using var k = SSHVaultCrypto.Unlock(created.Envelope, nextPassword);
                Check(SSHVaultCrypto.DecryptPayload(created.Envelope, k).SequenceEqual(plaintext), "randomized create / unlock");
                using var r = SSHVaultCrypto.Recover(created.Envelope, created.Recovery);
                Check(SSHVaultCrypto.DecryptPayload(created.Envelope, r).SequenceEqual(plaintext), "randomized recovery");
                Reject<CryptographicException>(() => SSHVaultCrypto.ChangePassword(value, k, nextPassword), "rewrap with another vault key");
                var emitted = new JsonObject { ["notice"] = "PUBLIC TEST FIXTURE; no user secrets", ["password"] = nextPassword, ["recovery_key"] = created.Recovery, ["plaintext"] = Convert.ToBase64String(plaintext), ["envelope"] = JsonNode.Parse(SSHVaultCrypto.Encode(created.Envelope)) };
                File.WriteAllText(output, emitted.ToJsonString());
                if (OperatingSystem.IsWindows()) FileChecks(created.Envelope, output + ".store");
            }
            Reject<ObjectDisposedException>(() => SSHVaultCrypto.DecryptPayload(created.Envelope, created.Key), "disposed key");
            // Password spaces and canonical forms must remain significant.
            var spaced = SSHVaultCrypto.Create(plaintext, "  twelve-space-password  ");
            using (spaced.Key) Reject<CryptographicException>(() => { using var k = SSHVaultCrypto.Unlock(spaced.Envelope, "twelve-space-password"); }, "trimmed password");
            var composed = SSHVaultCrypto.Create(plaintext, "fixture-é-password");
            using (composed.Key) Reject<CryptographicException>(() => { using var k = SSHVaultCrypto.Unlock(composed.Envelope, "fixture-e\u0301-password"); }, "normalized password");
        }
        finally { CryptographicOperations.ZeroMemory(plaintext); CryptographicOperations.ZeroMemory(recovered); }
    }
}
