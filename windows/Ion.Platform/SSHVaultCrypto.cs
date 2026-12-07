using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Ion.Platform;

// Platform cryptography only. Business payload validation and protected persistence
// must succeed separately before an application may import or save a vault.
public sealed record SSHVaultEnvelope
{
    [JsonPropertyName("version")] public required int Version { get; init; }
    [JsonPropertyName("id")] public required Guid Id { get; init; }
    [JsonPropertyName("salt")] public required byte[] Salt { get; init; }
    [JsonPropertyName("iterations")] public required int Iterations { get; init; }
    [JsonPropertyName("passwordWrap")] public required byte[] PasswordWrap { get; init; }
    [JsonPropertyName("recoveryWrap")] public required byte[] RecoveryWrap { get; init; }
    [JsonPropertyName("ciphertext")] public required byte[] Ciphertext { get; init; }
}

// Owns the DEK; no key is returned to UI, settings or diagnostics. Dispose when
// locking or abandoning an operation. Like other managed objects this is not
// thread safe: the future vault service must serialize access and lock events.
public sealed class SSHVaultKey : IDisposable
{
    byte[]? bytes;
    internal SSHVaultKey(byte[] value) => bytes = value;
    internal ReadOnlySpan<byte> Bytes => bytes ?? throw new ObjectDisposedException(nameof(SSHVaultKey));
    public void Dispose()
    {
        if (bytes is { } value) { CryptographicOperations.ZeroMemory(value); bytes = null; }
        GC.SuppressFinalize(this);
    }
    ~SSHVaultKey() { if (bytes is { } value) CryptographicOperations.ZeroMemory(value); }
}

public static class SSHVaultCrypto
{
    public const int Iterations = 600_000;
    public const int MaximumEnvelopeBytes = 32 * 1024 * 1024;
    public const int MaximumPayloadBytes = 16 * 1024 * 1024;
    static readonly UTF8Encoding Utf8 = new(false, true);
    static readonly JsonSerializerOptions Json = new() { MaxDepth = 8, UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow };

    public static SSHVaultEnvelope Decode(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length is 0 or > MaximumEnvelopeBytes) throw new InvalidDataException("Vault envelope size is invalid.");
        // JsonSerializer normally accepts duplicate keys. Reject them before any
        // expensive KDF or authentication to remove cross-parser ambiguity.
        var reader = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = 8 });
        var names = new HashSet<string>(StringComparer.Ordinal);
        try
        {
            while (reader.Read())
                if (reader.TokenType == JsonTokenType.PropertyName && (reader.CurrentDepth != 1 || !names.Add(reader.GetString()!)))
                    throw new InvalidDataException("Vault envelope contains duplicate or nested properties.");
            var value = JsonSerializer.Deserialize<SSHVaultEnvelope>(bytes, Json) ?? throw new InvalidDataException("Missing vault envelope.");
            Validate(value);
            return value;
        }
        catch (JsonException ex) { throw new InvalidDataException("Unsupported or malformed vault envelope.", ex); }
    }

    static void Validate(SSHVaultEnvelope value)
    {
        if (value.Version != 1 || value.Salt?.Length != 16 || value.Iterations is < 100_000 or > 2_000_000 || value.PasswordWrap?.Length != 60 || value.RecoveryWrap?.Length != 60 || value.Ciphertext == null || value.Ciphertext.Length is < 28 or > MaximumEnvelopeBytes)
            throw new InvalidDataException("Unsupported or malformed vault envelope.");
    }

    public static byte[] Encode(SSHVaultEnvelope value)
    {
        Validate(value);
        byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(value, Json);
        if (bytes.Length > MaximumEnvelopeBytes) throw new InvalidDataException("Vault envelope exceeds 32 MiB.");
        return bytes;
    }

    static byte[] Derive(string password, byte[] salt, int iterations)
    {
        // Do not trim or normalize. Apple derives from the original UTF-8 bytes.
        byte[] input = Utf8.GetBytes(password);
        try
        {
            if (input.Length is 0 or > 4096) throw new ArgumentException("Password must contain 1–4096 UTF-8 bytes.", nameof(password));
            return Rfc2898DeriveBytes.Pbkdf2(input, salt, iterations, HashAlgorithmName.SHA256, 32);
        }
        finally { CryptographicOperations.ZeroMemory(input); }
    }

    static void CheckNewPassword(string password)
    {
        if (new StringInfo(password).LengthInTextElements < 12 || Utf8.GetByteCount(password) > 4096)
            throw new ArgumentException("Use at least 12 characters and at most 4096 UTF-8 bytes.", nameof(password));
    }

    static byte[] Aad(Guid id, string kind) => Utf8.GetBytes($"Ion SSH vault v1:{id.ToString("D").ToUpperInvariant()}:{kind}");
    static byte[] Seal(ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> key, Guid id, string kind)
    {
        byte[] combined = new byte[12 + plaintext.Length + 16];
        RandomNumberGenerator.Fill(combined.AsSpan(0, 12));
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(combined.AsSpan(0, 12), plaintext, combined.AsSpan(12, plaintext.Length), combined.AsSpan(12 + plaintext.Length, 16), Aad(id, kind));
        return combined;
    }
    static byte[] Open(byte[] combined, ReadOnlySpan<byte> key, Guid id, string kind)
    {
        byte[] plaintext = new byte[combined.Length - 28];
        try
        {
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(combined.AsSpan(0, 12), combined.AsSpan(12, plaintext.Length), combined.AsSpan(12 + plaintext.Length, 16), plaintext, Aad(id, kind));
            return plaintext;
        }
        catch { CryptographicOperations.ZeroMemory(plaintext); throw; }
    }

    public static (SSHVaultEnvelope Envelope, SSHVaultKey Key, string Recovery) Create(ReadOnlySpan<byte> payload, string password)
    {
        CheckNewPassword(password);
        if (payload.Length > MaximumPayloadBytes) throw new InvalidDataException("Vault payload exceeds 16 MiB.");
        Guid id = Guid.NewGuid(); byte[] salt = RandomNumberGenerator.GetBytes(16);
        byte[] raw = RandomNumberGenerator.GetBytes(32), recovery = RandomNumberGenerator.GetBytes(32), wrapping = Derive(password, salt, Iterations);
        try
        {
            var envelope = new SSHVaultEnvelope { Version = 1, Id = id, Salt = salt, Iterations = Iterations,
                PasswordWrap = Seal(raw, wrapping, id, "password"), RecoveryWrap = Seal(raw, recovery, id, "recovery"), Ciphertext = Seal(payload, raw, id, "payload") };
            return (envelope, new SSHVaultKey(raw.ToArray()), Convert.ToHexString(recovery).ToLowerInvariant());
        }
        finally { CryptographicOperations.ZeroMemory(raw); CryptographicOperations.ZeroMemory(recovery); CryptographicOperations.ZeroMemory(wrapping); }
    }

    public static SSHVaultKey Unlock(SSHVaultEnvelope value, string password)
    {
        Validate(value); byte[] wrapping = Derive(password, value.Salt, value.Iterations);
        try { return new(Open(value.PasswordWrap, wrapping, value.Id, "password")); }
        finally { CryptographicOperations.ZeroMemory(wrapping); }
    }
    public static SSHVaultKey Recover(SSHVaultEnvelope value, string recovery)
    {
        Validate(value); string text = recovery.Trim();
        if (text.Length != 64 || text.Any(c => !char.IsAsciiHexDigit(c))) throw new ArgumentException("Invalid recovery key.", nameof(recovery));
        byte[] wrapping = Convert.FromHexString(text);
        try { return new(Open(value.RecoveryWrap, wrapping, value.Id, "recovery")); }
        finally { CryptographicOperations.ZeroMemory(wrapping); }
    }
    public static byte[] DecryptPayload(SSHVaultEnvelope value, SSHVaultKey key)
    {
        Validate(value); return Open(value.Ciphertext, key.Bytes, value.Id, "payload");
    }
    public static SSHVaultEnvelope ReplacePayload(SSHVaultEnvelope value, SSHVaultKey key, ReadOnlySpan<byte> payload)
    {
        Validate(value);
        if (payload.Length > MaximumPayloadBytes) throw new InvalidDataException("Vault payload exceeds 16 MiB.");
        byte[] check = DecryptPayload(value, key); CryptographicOperations.ZeroMemory(check);
        return value with { Ciphertext = Seal(payload, key.Bytes, value.Id, "payload") };
    }
    internal static byte[] OpenSync(SSHVaultEnvelope value, SSHVaultKey key) => Open(value.Ciphertext, key.Bytes, value.Id, "cloud-sync");
    internal static SSHVaultEnvelope SealSync(SSHVaultEnvelope header, SSHVaultKey key, ReadOnlySpan<byte> payload) => header with { Ciphertext = Seal(payload, key.Bytes, header.Id, "cloud-sync") };
    internal static SSHVaultEnvelope SealLocal(SSHVaultEnvelope header, SSHVaultKey key, ReadOnlySpan<byte> payload) => header with { Ciphertext = Seal(payload, key.Bytes, header.Id, "payload") };
    public static SSHVaultEnvelope ChangePassword(SSHVaultEnvelope value, SSHVaultKey key, string password)
    {
        Validate(value); CheckNewPassword(password);
        // Authenticate this key against the envelope before rewrapping it.
        byte[] check = DecryptPayload(value, key); CryptographicOperations.ZeroMemory(check);
        byte[] salt = RandomNumberGenerator.GetBytes(16), wrapping = Derive(password, salt, Iterations);
        try { return value with { Salt = salt, Iterations = Iterations, PasswordWrap = Seal(key.Bytes, wrapping, value.Id, "password") }; }
        finally { CryptographicOperations.ZeroMemory(wrapping); }
    }
    internal static (SSHVaultEnvelope Envelope,string Recovery) RenewRecovery(SSHVaultEnvelope value,SSHVaultKey key)
    {
        Validate(value);byte[] check=DecryptPayload(value,key);CryptographicOperations.ZeroMemory(check);var recovery=RandomNumberGenerator.GetBytes(32);
        try{return(value with{RecoveryWrap=Seal(key.Bytes,recovery,value.Id,"recovery")},Convert.ToHexString(recovery).ToLowerInvariant());}finally{CryptographicOperations.ZeroMemory(recovery);}
    }

}
