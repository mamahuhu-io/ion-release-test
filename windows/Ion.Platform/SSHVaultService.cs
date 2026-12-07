using System.Runtime.Versioning;
using System.Security.Cryptography;

namespace Ion.Platform;

public sealed class SSHRestorePreview : IDisposable
{
    internal readonly byte[] Bytes, Digest, OriginalDigest;
    internal readonly SSHVaultEnvelope Envelope;
    internal readonly SSHVaultKey Key;
    internal readonly long Epoch;
    internal readonly SSHDocument Document;
    public int Hosts => Document.Hosts.Length;
    public int Groups => Document.Groups.Length;
    internal SSHRestorePreview(byte[] bytes, byte[] original, SSHVaultEnvelope envelope, SSHVaultKey key, SSHDocument document, long epoch)
    { Epoch = epoch; Bytes = bytes.ToArray(); Digest = SHA256.HashData(bytes); OriginalDigest = SHA256.HashData(original); Envelope = envelope; Key = key; Document = document; }
    public void Dispose() => Key.Dispose();
}
[SupportedOSPlatform("windows")]
public sealed record SSHConnectionSummary(string Alias,string Title,string Subtitle,bool Favorite,string Group,SSHCatalogEntry? Entry=null)
{
    public string Id=>Entry?.Id??"vault:"+Alias;
}

public sealed partial class SSHVaultService : IDisposable
{
    readonly SSHVaultFile file;
    readonly string dataDirectory;
    readonly SemaphoreSlim gate = new(1);
    readonly Timer timer;
    SSHVaultEnvelope? envelope;
    SSHVaultKey? key;
    SSHDocument? document;
    byte[] ciphertext;
    long generation;
    bool disposed;
    long lastUseTicks = DateTime.UtcNow.Ticks;
    public void Touch() { if(IsUnlocked) Interlocked.Exchange(ref lastUseTicks,DateTime.UtcNow.Ticks); }
    void NotifyLock() { if(LockRequested is {} callbacks) foreach(Action callback in callbacks.GetInvocationList()) try { callback(); } catch { /* UI observers cannot prevent key disposal. */ } }
    public TimeSpan AutoLockInterval { get; set; } = TimeSpan.FromMinutes(5);
    public bool Exists => ciphertext.Length != 0;
    public bool IsUnlocked => Volatile.Read(ref document) != null;
    public event Action? LockRequested;
    public SSHVaultService(AppPaths paths)
    {
        dataDirectory = paths.Data;
        file = new(paths.Data);
        try { ciphertext = file.Read() ?? []; }
        catch { file.Dispose(); throw; }
        timer = new(_ => { if (IsUnlocked && TimeSpan.FromTicks(DateTime.UtcNow.Ticks-Interlocked.Read(ref lastUseTicks)) >= AutoLockInterval) _ = LockAsync(); }, null, TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(10));
    }
    void Current(long epoch, CancellationToken token)
    { ObjectDisposedException.ThrowIf(disposed, this); token.ThrowIfCancellationRequested(); if (epoch != Interlocked.Read(ref generation)) throw new OperationCanceledException("Vault locked during operation."); }
    async Task<T> Serial<T>(Func<long, T> operation, CancellationToken token)
    {
        long epoch = Interlocked.Read(ref generation);
        await gate.WaitAsync(token).ConfigureAwait(false);
        try { Current(epoch, token); return await Task.Run(() => { Current(epoch, token); var value = operation(epoch); return value; }, token).ConfigureAwait(false); }
        finally { gate.Release(); }
    }
    public Task<string> CreateAsync(string password, CancellationToken token = default) => Serial(epoch =>
    {
        if (Exists) throw new InvalidOperationException("A vault already exists.");
        byte[] payload = new SSHDocument().Encode();
        try
        {
            var created = SSHVaultCrypto.Create(payload, password);
            try { var parsed = SSHDocument.Parse(payload); Current(epoch, token); byte[] bytes = SSHVaultCrypto.Encode(created.Envelope); file.Write(bytes); envelope = created.Envelope; key = created.Key; document = parsed; ciphertext = bytes; Touch(); return created.Recovery; }
            catch { created.Key.Dispose(); throw; }
        }
        finally { CryptographicOperations.ZeroMemory(payload); }
    }, token);
    public Task UnlockAsync(string secret, bool recovery = false, CancellationToken token = default) => Serial(epoch =>
    {
        if (IsUnlocked) throw new InvalidOperationException("Lock before unlocking again.");
        var bytes = file.Read() ?? throw new FileNotFoundException("No vault found.");
        ciphertext = bytes;
        var value = SSHVaultCrypto.Decode(bytes);
        var unlocked = recovery ? SSHVaultCrypto.Recover(value, secret) : SSHVaultCrypto.Unlock(value, secret);
        try
        {
            byte[] payload = SSHVaultCrypto.DecryptPayload(value, unlocked);
            try { var parsed = SSHDocument.Parse(payload); Current(epoch, token); key?.Dispose(); key = unlocked; envelope = value; document = parsed; ciphertext = bytes; Touch(); }
            finally { CryptographicOperations.ZeroMemory(payload); }
        }
        catch { unlocked.Dispose(); throw; }
        return true;
    }, token);
    public async Task LockAsync()
    {
        Interlocked.Increment(ref generation); NotifyLock();
        await gate.WaitAsync().ConfigureAwait(false);
        try { key?.Dispose(); key = null; document = null; envelope = null; }
        finally { gate.Release(); }
    }
    void Unlocked() { if (key == null || document == null || envelope == null) throw new InvalidOperationException("Unlock the SSH vault first."); }
    // A secret-free UI projection. Passive refresh must not extend the unlock lifetime.
    public Task<SSHConnectionSummary[]> ConnectionSummariesAsync(CancellationToken token=default)=>Serial(_=>
    {
        Unlocked();var catalog=document!.Catalog["hosts"]!.AsArray();var groups=document.GroupChoices;
        return document.Hosts.Select(h=>
        {
            var record=catalog.FirstOrDefault(n=>n?["alias"]?.GetValue<string>()==h.Connection.Alias&&n?["origin"]?.GetValue<string>()=="managed");
            string name=record?["displayName"]?.GetValue<string>()??"",groupId=record?["groupID"]?.GetValue<string>()??"";
            return new SSHConnectionSummary(h.Connection.Alias,string.IsNullOrWhiteSpace(name)?h.Connection.Alias:name,$"{h.Connection.User}@{h.Connection.Hostname}:{h.Connection.Port}",record?["favorite"]?.GetValue<bool>()==true,groups.FirstOrDefault(g=>g.Id.ToString().Equals(groupId,StringComparison.OrdinalIgnoreCase))?.PathName??"");
        }).ToArray();
    },token);
    public Task<SSHDocument> SnapshotAsync(CancellationToken token = default) => Serial(_ => { Unlocked(); Touch(); return document!.Clone(); }, token);
    public Task EditAsync(Action<SSHDocument> edit, CancellationToken token = default) => Serial(epoch =>
    {
        Unlocked(); if (document!.ReadOnly) throw new InvalidOperationException("Cloud-associated vault is read-only in this version.");
        var copy = document.Clone(); edit(copy); byte[] payload = copy.Encode();
        try { var updated = SSHVaultCrypto.ReplacePayload(envelope!, key!, payload); Current(epoch, token); var bytes = SSHVaultCrypto.Encode(updated); file.Write(bytes); envelope = updated; ciphertext = bytes; document = copy; Touch(); }
        finally { CryptographicOperations.ZeroMemory(payload); }
        return true;
    }, token);
    public Task ChangePasswordAsync(string password, CancellationToken token = default) => Serial(epoch =>
    {
        Unlocked(); if (document!.ReadOnly) throw new InvalidOperationException("Cloud-associated vault is read-only in this version.");
        var changed = SSHVaultCrypto.ChangePassword(envelope!, key!, password); Current(epoch, token); var bytes = SSHVaultCrypto.Encode(changed); file.Write(bytes); envelope = changed; ciphertext = bytes; Touch(); return true;
    }, token);
    public Task<byte[]> BackupAsync(CancellationToken token = default) => Serial(_ => { if (!Exists) throw new FileNotFoundException("No vault found."); return file.ReadUnchanged() ?? throw new FileNotFoundException("No vault found."); }, token);
    public Task<SSHRestorePreview> PreviewRestoreAsync(byte[] bytes, string secret, bool recovery = false, CancellationToken token = default) => Serial(epoch =>
    {
        var value = SSHVaultCrypto.Decode(bytes); var unlocked = recovery ? SSHVaultCrypto.Recover(value, secret) : SSHVaultCrypto.Unlock(value, secret);
        try
        {
            byte[] payload = SSHVaultCrypto.DecryptPayload(value, unlocked);
            try { var parsed = SSHDocument.Parse(payload); if (parsed.ReadOnly) throw new InvalidOperationException("Restore a cloud-associated vault using a sync-capable client."); parsed.RebindAfterRestore(); if(parsed.Root["sync"] is {} state)state["enabled"]=false; Current(epoch, token); return new SSHRestorePreview(bytes, ciphertext, value, unlocked, parsed, epoch); }
            finally { CryptographicOperations.ZeroMemory(payload); }
        }
        catch { unlocked.Dispose(); throw; }
    }, token);
    public Task RestoreAsync(SSHRestorePreview preview, byte[] currentBackupBytes, CancellationToken token = default) => Serial(epoch =>
    {
        if (preview.Epoch != epoch) throw new OperationCanceledException("Vault was locked after restore preview.");
        if (!CryptographicOperations.FixedTimeEquals(SHA256.HashData(currentBackupBytes), preview.Digest) || !CryptographicOperations.FixedTimeEquals(SHA256.HashData(ciphertext), preview.OriginalDigest)) throw new IOException("Backup or current vault changed after preview.");
        byte[] payload = preview.Document.Encode();
        try
        {
            var updated = SSHVaultCrypto.ReplacePayload(preview.Envelope, preview.Key, payload); var bytes = SSHVaultCrypto.Encode(updated); var retainedKey = new SSHVaultKey(preview.Key.Bytes.ToArray());
            try { Current(epoch, token); file.Write(bytes); key?.Dispose(); key = retainedKey; document = preview.Document.Clone(); envelope = updated; ciphertext = bytes; Touch(); }
            catch { retainedKey.Dispose(); throw; }
        }
        finally { CryptographicOperations.ZeroMemory(payload); }
        return true;
    }, token);
    public void Dispose()
    {
        if (disposed) return; disposed = true; Interlocked.Increment(ref generation); timer.Dispose(); NotifyLock();
        gate.Wait(); try { key?.Dispose(); key = null; document = null; syncCredentials?.Dispose(); file.Dispose(); } finally { gate.Release(); }
    }
}
