namespace Ion.Platform;

// Mirrors macOS AutomaticTitleContext: location · program, with explicit overrides
// owned by the workspace. Terminal reports are display data, never filesystem input.
public sealed record SessionTitleContext(string? Path = null, string? Job = null, string? Remote = null,
    string? Home = null, string? ReportedTitle = null, string Fallback = "Ion")
{
    public static string Clean(string? value, int limit = 4096) => new((value ?? "").Where(c => !char.IsControl(c) && c is not (>= '\u202a' and <= '\u202e') and not (>= '\u2066' and <= '\u2069')).Take(limit).ToArray());
    public static string Directory(string? path, int depth = 1)
    {
        string p = Clean(path).Replace('\\', '/').TrimEnd('/');
        if (p.Length == 0) return string.IsNullOrEmpty(path) ? "" : "/";
        if (p.Length == 2 && p[1] == ':') return p + "\\";
        return string.Join(" / ", p.Split('/', StringSplitOptions.RemoveEmptyEntries).TakeLast(depth));
    }
    public static string Program(string? command)
    {
        string text = Clean(command).Trim(); if (text.Length == 0) return "";
        string token = text[0] is '\'' or '"' ? text[1..].Split(text[0])[0] : text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)[0];
        return token.Replace('\\', '/').Split('/').Last();
    }
    public string Label(int depth = 1)
    {
        string location = Remote == null && Home != null && string.Equals(Path?.Replace('\\','/').TrimEnd('/'), Home.Replace('\\','/').TrimEnd('/'), StringComparison.OrdinalIgnoreCase) ? "~" : Directory(Path, depth);
        if (!string.IsNullOrEmpty(Remote)) location = Clean(Remote) + (location.Length == 0 ? "" : ": " + location);
        string result = string.Join(" · ", new[] { location, Program(Job) }.Where(x => x.Length > 0));
        return result.Length > 0 ? result : Clean(string.IsNullOrWhiteSpace(ReportedTitle) ? Fallback : ReportedTitle);
    }
    public string Details => string.Join("\n", new[] { Remote, Path, Program(Job), Clean(ReportedTitle) }.Where(x => !string.IsNullOrEmpty(x)).Distinct());
    public static SessionTitleContext FromReport(string title, string uri, string job, bool commandRunning,
        bool integrated, string startingDirectory, string fallback, string? remote = null)
    {
        string? path = null, host = remote;
        bool drive=uri.Length>=3 && char.IsAsciiLetter(uri[0]) && uri[1]==':' && uri[2] is '\\' or '/';
        bool unc=uri.StartsWith(@"\\") && uri.Split('\\',StringSplitOptions.RemoveEmptyEntries).Length>=2;
        if (!drive && !unc && Uri.TryCreate(uri, UriKind.Absolute, out var report) && report.Scheme is "file" or "kitty-shell-cwd" &&
            report.Host.Length > 0 && report.UserInfo.Length == 0 && report.IsDefaultPort && report.Query.Length == 0 && report.Fragment.Length == 0)
        {
            string candidate = Uri.UnescapeDataString(report.AbsolutePath);
            bool local = report.Host.Equals(Environment.MachineName, StringComparison.OrdinalIgnoreCase) || report.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase);
            if (candidate.StartsWith('/') && !candidate.Any(char.IsControl) && (remote == null || !local))
            {
                path = candidate.Length > 3 && candidate[2] == ':' ? candidate[1..] : candidate;
                if (remote == null && !local) host = report.Host;
            }
        }
        string activeJob = commandRunning ? (string.IsNullOrEmpty(job) ? title : job) : "";
        // OSC 9;9 carries a raw Windows path. Accept it only on a local
        // transport; it must never supply a directory to a managed SSH session.
        if(remote==null && (drive || unc) && !uri.Any(char.IsControl)) { path=uri; host=null; }
        string program = Program(activeJob);
        // A locally launched ssh is remote even when its destination is unknown.
        bool unknownSSH = remote == null && (program.Equals("ssh",StringComparison.OrdinalIgnoreCase) || program.Equals("ssh.exe",StringComparison.OrdinalIgnoreCase));
        if (unknownSSH && host == null) path = null;
        if (path == null && remote == null && !unknownSSH && uri.Length == 0 && (!integrated && title.Length == 0)) path = startingDirectory;
        return new(path, activeJob, host, remote == null ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) : null,
            integrated && !commandRunning ? null : title, fallback);
    }
}

public sealed class SessionTitleNames
{
    readonly Dictionary<Guid, Dictionary<string, int>> numbers = [];
    public Dictionary<Guid,string> Labels(IReadOnlyList<(Guid Id, SessionTitleContext Context)> entries)
    {
        foreach (var id in numbers.Keys.Except(entries.Select(x=>x.Id)).ToArray()) numbers.Remove(id);
        var labels = entries.ToDictionary(x=>x.Id,x=>x.Context.Label());
        foreach (var group in entries.GroupBy(x=>x.Context.Label()).Where(g=>g.Count()>1))
        {
            int depth=1; int max=group.Max(x=>(x.Context.Path??"").Replace('\\','/').Split('/').Length);
            while(depth<max && group.GroupBy(x=>x.Context.Label(depth)).Any(g=>g.Select(x=>x.Context.Path).Distinct().Count()>1)) depth++;
            foreach(var entry in group)labels[entry.Id]=entry.Context.Label(depth);
        }
        foreach(var group in entries.GroupBy(x=>labels[x.Id]))
        {
            string label=group.Key;var used=new HashSet<int>();
            if(group.Count()>1)
            {
                foreach(var e in group)if(numbers.TryGetValue(e.Id,out var history) && history.TryGetValue(label,out int n))used.Add(n);
                foreach(var e in group)
                {
                    if(!numbers.TryGetValue(e.Id,out var history))numbers[e.Id]=history=[];
                    if(!history.ContainsKey(label)){int n=1;while(used.Contains(n))n++;history[label]=n;used.Add(n);}
                }
            }
            foreach(var e in group)if(numbers.TryGetValue(e.Id,out var history) && history.TryGetValue(label,out int n))labels[e.Id]=label+" #"+n;
        }
        return labels;
    }
}
