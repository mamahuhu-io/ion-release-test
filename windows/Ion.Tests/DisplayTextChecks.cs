using Ion.Platform;

static class DisplayTextChecks
{
    public static void Run()
    {
        int count=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);count++;Console.WriteLine("PASS display text "+label);}
        Check(SFTPEntry.DisplayText("A2")+" · "+SFTPEntry.DisplayText("root@a2.4655.cn:22")=="A2 · root@a2.4655.cn:22","plain connection label has no synthetic quotes");
        foreach(string value in new[]{"", "x", "中文 😀 é", @"F:\Ion\Downloads\中文 file.txt", "file \"real quote\".txt", "trailing space "})
            Check(SFTPEntry.DisplayText(value)==value,"ordinary label preserves text exactly");
        string unsafeText="line\n\t\0\u202e\u2066\u200f\u2028\u2029";string shown=SFTPEntry.DisplayText(unsafeText);
        Check(shown=="line\\u{A}\\u{9}\\u{0}\\u{202E}\\u{2066}\\u{200F}\\u{2028}\\u{2029}","control and directional characters remain visible escapes");
        Check(unsafeText.Contains('\n')&&unsafeText.Contains('\u202e'),"formatting never mutates the source identity");
        Check(SFTPEntry.DisplayName(@"F:\Ion") == "\"F:\\\\Ion\"","diagnostic quoted format is preserved");
        Console.WriteLine($"PASS display text {count} checks");
    }
}
