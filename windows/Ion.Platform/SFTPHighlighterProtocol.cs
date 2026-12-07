using System.Text;
using System.Text.Json;

namespace Ion.Platform;

public sealed record SFTPHighlightLanguage(string Id, string Name);
public sealed record SFTPHighlightSpan(int Start, int End, string Role);
public sealed record SFTPHighlightResult(string Status, string? Language, IReadOnlyList<SFTPHighlightSpan> Spans);
public sealed record SFTPHighlightInfo(string Name, string Version, IReadOnlyList<SFTPHighlightLanguage> Languages,
    int TextBytes, int RequestBytes, int ResponseBytes, int Spans, int BudgetMs);

public static class SFTPHighlighterProtocol
{
    public const int InfoBytes = 256 * 1024;
    static readonly UTF8Encoding Utf8 = new(false, true);
    static InvalidDataException Invalid() => new("Invalid highlighter protocol response.");

    public static SFTPHighlightInfo ReadInfo(byte[] data)
    {
        if (data.Length > InfoBytes) throw Invalid();
        using var document = JsonDocument.Parse(data);
        var root = document.RootElement;
        Fields(root, "protocol", "extension_id", "name", "version", "languages", "roles", "limits");
        Number(root, "protocol", 1);
        Identifier(root.GetProperty("extension_id"));
        string name = Name(root.GetProperty("name"));
        string version = Identifier(root.GetProperty("version"));
        var languages = new List<SFTPHighlightLanguage>();
        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var language in Array(root, "languages", 512).EnumerateArray())
        {
            Fields(language, "id", "name", "extensions", "filenames", "content_detection");
            string id = Identifier(language.GetProperty("id"));
            if (id == "auto" || !ids.Add(id)) throw Invalid();
            languages.Add(new(id, Name(language.GetProperty("name"))));
            foreach (var entry in Array(language, "extensions", 64).EnumerateArray())
            {
                string extension = Filename(entry.GetString() ?? "");
                if (extension.StartsWith('.')) throw Invalid();
            }
            foreach (var entry in Array(language, "filenames", 64).EnumerateArray()) Filename(entry.GetString() ?? "");
            language.GetProperty("content_detection").GetBoolean();
        }
        var roles = new HashSet<string>(StringComparer.Ordinal);
        foreach (var role in Array(root, "roles", 64).EnumerateArray())
            if (!roles.Add(Identifier(role))) throw Invalid();
        var limits = root.GetProperty("limits");
        Fields(limits, "text_bytes", "request_bytes", "response_bytes", "spans", "budget_ms");
        return new(name, version, languages.AsReadOnly(), Number(limits, "text_bytes", 512 * 1024),
            Number(limits, "request_bytes", 4 * 1024 * 1024), Number(limits, "response_bytes", 8 * 1024 * 1024),
            Number(limits, "spans", 40000), Number(limits, "budget_ms", 500));
    }

    public static string Normalize(string text) => text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');

    public static byte[]? Request(string text, string path, string language, string id, SFTPHighlightInfo info)
    {
        if (Utf8.GetByteCount(text) > info.TextBytes) return null;
        if (language != "auto" && !info.Languages.Any(x => x.Id == language)) return null;
        var basename = path[(path.LastIndexOfAny(['/', '\\']) + 1)..];
        if (!ValidFilename(basename)) basename = "untitled";
        var data = JsonSerializer.SerializeToUtf8Bytes(new
        {
            protocol = 1, id, operation = "highlight", language, filename = basename, text, budget_ms = info.BudgetMs
        });
        return data.Length <= info.RequestBytes ? data : null;
    }

    public static SFTPHighlightResult ReadResponse(byte[] data, string id, string language, string text, SFTPHighlightInfo info)
    {
        if (data.Length > info.ResponseBytes) throw Invalid();
        using var document = JsonDocument.Parse(data);
        var root = document.RootElement;
        Fields(root, "protocol", "id", "status", "language", "spans");
        Number(root, "protocol", 1);
        if (root.GetProperty("id").GetString() != id) throw Invalid();
        string status = root.GetProperty("status").GetString() ?? "";
        if (status is not ("ok" or "unsupported_language" or "too_large" or "budget_exceeded" or "error"))
            throw Invalid();
        var languageValue = root.GetProperty("language");
        string? detected = languageValue.ValueKind == JsonValueKind.Null ? null : Identifier(languageValue);
        if (detected == null ? status == "ok" :
            !info.Languages.Any(x => x.Id == detected) || (language != "auto" && detected != language))
            throw Invalid();
        var entries = Array(root, "spans", info.Spans);
        if (status != "ok" && entries.GetArrayLength() != 0) throw Invalid();
        var spans = new List<SFTPHighlightSpan>(entries.GetArrayLength());
        int position = 0, index = 0;
        var runes = text.EnumerateRunes().GetEnumerator();
        int IndexAt(int boundary)
        {
            while (position < boundary && runes.MoveNext())
            {
                position += runes.Current.Utf8SequenceLength;
                index += runes.Current.Utf16SequenceLength;
            }
            if (position != boundary) throw Invalid();
            return index;
        }
        int previous = 0;
        foreach (var entry in entries.EnumerateArray())
        {
            Fields(entry, "start", "end", "role");
            int start = Number(entry, "start", info.TextBytes, minimum: 0);
            int end = Number(entry, "end", info.TextBytes);
            if (start < previous || end <= start) throw Invalid();
            string role = Identifier(entry.GetProperty("role"));
            spans.Add(new(IndexAt(start), IndexAt(end), role));
            previous = end;
        }
        return new(status, detected, spans.AsReadOnly());
    }

    static void Fields(JsonElement value, params string[] names)
    {
        var expected = new HashSet<string>(names, StringComparer.Ordinal);
        foreach (var property in value.EnumerateObject())
            if (!expected.Remove(property.Name)) throw Invalid();
        if (expected.Count != 0) throw Invalid();
    }

    static int Number(JsonElement value, string key, int maximum, int minimum = 1)
    {
        if (!value.GetProperty(key).TryGetInt32(out int number) || number < minimum || number > maximum)
            throw Invalid();
        return number;
    }

    static JsonElement Array(JsonElement value, string key, int maximum)
    {
        var array = value.GetProperty(key);
        if (array.GetArrayLength() > maximum) throw Invalid();
        return array;
    }

    static string Identifier(JsonElement value)
    {
        string text = value.GetString() ?? "";
        if (text.Length is < 1 or > 64 || text.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('.' or '_' or '-')))
            throw Invalid();
        return text;
    }

    static string Name(JsonElement value)
    {
        string text = value.GetString() ?? "";
        if (Utf8.GetByteCount(text) is < 1 or > 128 || text.Any(char.IsControl)) throw Invalid();
        return text;
    }

    static string Filename(string value) => ValidFilename(value) ? value : throw Invalid();
    static bool ValidFilename(string value) => value is not ("." or "..") &&
        Utf8.GetByteCount(value) is >= 1 and <= 255 && !value.Any(c => c is '/' or '\\' || char.IsControl(c));
}
