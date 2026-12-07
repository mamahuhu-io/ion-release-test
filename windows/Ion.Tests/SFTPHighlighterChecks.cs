using System.Text.Json;
using Ion.Platform;

static class SFTPHighlighterChecks
{
    public static void Run(string fixtures)
    {
        byte[] Read(string name) => File.ReadAllBytes(Path.Combine(fixtures, "valid", name + ".json"));
        var info = SFTPHighlighterProtocol.ReadInfo(Read("info"));
        using var request = JsonDocument.Parse(Read("request"));
        string text = request.RootElement.GetProperty("text").GetString()!;
        var result = SFTPHighlighterProtocol.ReadResponse(Read("response"), "fixture-1", "rust", text, info);
        if (result.Status != "ok" || result.Spans.Count != 2 ||
            text[result.Spans[1].Start..result.Spans[1].End] != "1")
            throw new Exception("UTF-8 ranges did not map to the expected UTF-16 token.");
        var fallback = SFTPHighlighterProtocol.ReadResponse(Read("fallback"), "fixture-1", "rust", text, info);
        if (fallback.Status == "ok" || fallback.Spans.Count != 0)
            throw new Exception("Fallback must contain no syntax ranges.");

        foreach (string file in Directory.EnumerateFiles(Path.Combine(fixtures, "invalid"), "*.json"))
        {
            try { SFTPHighlighterProtocol.ReadResponse(File.ReadAllBytes(file), "fixture-1", "rust", text, info); }
            catch (Exception ex) when (ex is InvalidDataException or InvalidOperationException or JsonException)
            {
                continue;
            }
            throw new Exception("Accepted invalid fixture: " + Path.GetFileName(file));
        }
        var normalized = SFTPHighlighterProtocol.Normalize("let 中文😀 = 1;\r\n\r");
        using var outbound = JsonDocument.Parse(SFTPHighlighterProtocol.Request(normalized,
            "/remote/example.rs", "auto", "next", info)!);
        if (outbound.RootElement.GetProperty("text").GetString() != "let 中文😀 = 1;\n\n" ||
            outbound.RootElement.GetProperty("filename").GetString() != "example.rs")
            throw new Exception("Request did not preserve normalized text and strip the path.");
        Console.WriteLine("PASS highlighter v1 fixtures, Unicode offsets, line endings and filename");
    }
}
