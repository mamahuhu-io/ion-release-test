using System.IO.Compression;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Ion.Updates;

public static class UpdateArchive
{
    public static void ValidateInstallation(string directory)
    {
        directory = Path.GetFullPath(directory);
        if ((File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("Installation root is a link.");
        var inventory = Path.Combine(directory, "ion-installation.json");
        if ((File.GetAttributes(inventory) & FileAttributes.ReparsePoint) != 0 || new FileInfo(inventory).Length > 8 * 1024 * 1024)
            throw new InvalidDataException("Invalid installation inventory.");
        using var json = JsonDocument.Parse(File.ReadAllBytes(inventory));
        if (json.RootElement.GetProperty("product").GetString() != "io.mamahuhu.ion")
            throw new InvalidDataException("Not an official Ion portable installation.");
        var expected = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "ion-installation.json" };
        var expectedDirectories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var value in json.RootElement.GetProperty("files").EnumerateArray())
        {
            var name = value.GetString() ?? "";
            ValidateName(name);
            if (!expected.Add(name)) throw new InvalidDataException("Duplicate installation inventory entry.");
            var parent = name.LastIndexOf('/');
            while (parent >= 0)
            {
                expectedDirectories.Add(name[..parent]);
                parent = name.LastIndexOf('/', parent - 1);
            }
        }
        var actual = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        void Visit(string folder)
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(folder))
            {
                var attributes = File.GetAttributes(entry);
                if ((attributes & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException("Installation contains a link.");
                var relative = Path.GetRelativePath(directory, entry).Replace('\\', '/');
                if ((attributes & FileAttributes.Directory) != 0)
                {
                    if (!expectedDirectories.Contains(relative)) throw new InvalidDataException("Installation contains an unrelated directory.");
                    Visit(entry);
                }
                else actual.Add(relative);
            }
        }
        Visit(directory);
        if (!actual.SetEquals(expected)) throw new InvalidDataException("Installation contains missing or unrelated files. Extract an official ZIP into a dedicated folder.");
    }

    static void ValidateName(string name)
    {
        if (name.Length == 0 || name.IndexOfAny([':', '<', '>', '\"', '|', '?', '*', '\\']) >= 0 ||
            name.Any(char.IsControl) || name.Split('/').Any(part => part.Length == 0 || part is "." or ".." ||
                part.EndsWith('.') || part.EndsWith(' ') ||
                Regex.IsMatch(part, @"\A(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\..*)?\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)))
            throw new InvalidDataException("Unsafe Windows archive path.");
    }

    public static void Extract(string archivePath, string staged)
    {
        staged = Path.GetFullPath(staged);
        if (Directory.Exists(staged) || File.Exists(staged)) throw new InvalidDataException("Staging destination already exists.");
        using var archive = ZipFile.OpenRead(archivePath);
        long expanded = 0;
        if (archive.Entries.Count > 50000) throw new InvalidDataException("Too many archive entries.");
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in archive.Entries)
        {
            var name = entry.FullName.Replace('\\', '/');
            var destination = Path.GetFullPath(Path.Combine(staged, name));
            ValidateName(name.EndsWith('/') ? name[..^1] : name);
            if (
                !destination.StartsWith(staged + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
                !names.Add(destination) || (entry.ExternalAttributes & 0x400) != 0 ||
                ((entry.ExternalAttributes >> 16) & 0xF000) is not (0 or 0x4000 or 0x8000) ||
                (expanded += entry.Length) > 4L * 1024 * 1024 * 1024)
                throw new InvalidDataException("Unsafe update archive.");
        }
        archive.ExtractToDirectory(staged);
    }

    // All paths are siblings so renames stay on one volume. Data under AppPaths is never accessed.
    public static void Swap(string target, string staged, string backup, Action<string> launch)
    {
        target = Path.GetFullPath(target); staged = Path.GetFullPath(staged); backup = Path.GetFullPath(backup);
        if (new[] { target, staged, backup }.Distinct(StringComparer.OrdinalIgnoreCase).Count() != 3 ||
            !string.Equals(Path.GetDirectoryName(target), Path.GetDirectoryName(staged), StringComparison.OrdinalIgnoreCase) ||
            !string.Equals(Path.GetDirectoryName(target), Path.GetDirectoryName(backup), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Update directories must be distinct siblings.");
        Directory.Move(target, backup);
        bool installed = false;
        try
        {
            Directory.Move(staged, target); installed = true;
            launch(Path.Combine(target, "Ion.App.exe"));
        }
        catch (Exception installError)
        {
            try
            {
                if (installed) Directory.Move(target, staged + "-failed");
                Directory.Move(backup, target);
            }
            catch (Exception rollbackError)
            {
                throw new AggregateException("Update and rollback failed. Preserve the backup and staging directories for recovery.", installError, rollbackError);
            }
            throw;
        }
    }
}
