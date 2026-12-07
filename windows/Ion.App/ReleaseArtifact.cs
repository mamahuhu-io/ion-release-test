using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;

namespace Ion.Updates;

public sealed record AssemblyUpdateIdentity(string Name, Version Version, IReadOnlyDictionary<string, string> Metadata);

public static class ReleaseArtifact
{
    public static AssemblyUpdateIdentity ReadIdentity(string path)
    {
        using var stream = File.OpenRead(path);
        using var pe = new PEReader(stream);
        if (!pe.HasMetadata) throw new InvalidDataException("Missing managed assembly metadata.");
        var reader = pe.GetMetadataReader();
        var assembly = reader.GetAssemblyDefinition();
        var metadata = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var handle in assembly.GetCustomAttributes())
        {
            var attribute = reader.GetCustomAttribute(handle);
            if (attribute.Constructor.Kind != HandleKind.MemberReference) continue;
            var constructor = reader.GetMemberReference((MemberReferenceHandle)attribute.Constructor);
            if (constructor.Parent.Kind != HandleKind.TypeReference) continue;
            var type = reader.GetTypeReference((TypeReferenceHandle)constructor.Parent);
            if (reader.GetString(type.Namespace) != "System.Reflection" || reader.GetString(type.Name) != "AssemblyMetadataAttribute") continue;
            var blob = reader.GetBlobReader(attribute.Value);
            if (blob.ReadUInt16() != 1) throw new InvalidDataException("Invalid assembly metadata attribute.");
            var key = blob.ReadSerializedString(); var value = blob.ReadSerializedString();
            if (key == null || value == null || !metadata.TryAdd(key, value)) throw new InvalidDataException("Duplicate or invalid assembly metadata.");
        }
        return new(reader.GetString(assembly.Name), assembly.Version, metadata);
    }

    public static void VerifyDirectory(string directory, string repository, string publicKey, string version, string architecture)
    {
        foreach (var relative in new[] { "Ion.App", "updater/Ion.Updater" })
            VerifyComponent(directory, relative, repository, publicKey, version, architecture);
    }

    internal static void VerifyComponent(string directory, string relative, string repository, string publicKey, string version, string architecture)
    {
        var expectedMachine = architecture switch { "x64" => Machine.Amd64, "arm64" => Machine.Arm64, _ => throw new InvalidDataException("Unknown architecture.") };
        var identity = ReadIdentity(Path.Combine(directory, relative + ".dll"));
        if (identity.Name != Path.GetFileName(relative) || identity.Version != Version.Parse(version) ||
            identity.Metadata.GetValueOrDefault("IonUpdateRepository") != repository ||
            identity.Metadata.GetValueOrDefault("IonUpdatePublicKey") != publicKey)
            throw new InvalidDataException("Assembly name, version, repository or update public key mismatch: " + relative);
        using var stream = File.OpenRead(Path.Combine(directory, relative + ".exe"));
        using var pe = new PEReader(stream);
        if (pe.PEHeaders.CoffHeader.Machine != expectedMachine)
            throw new InvalidDataException("Executable architecture mismatch: " + relative);
    }
}
