using System.Text.Json;
using Ion.Platform;
using Ion.NativeBridge;

static class TitleChecks
{
    static void Check(bool ok,string name){if(!ok)throw new Exception("Titles: "+name);Console.WriteLine("PASS titles "+name);}
    public static void Run()
    {
        using var vectors=typeof(TitleChecks).Assembly.GetManifestResourceStream("Ion.Tests.Fixtures.session-titles.json")!;
        using var cases=JsonDocument.Parse(vectors);
        foreach(var c in cases.RootElement.EnumerateArray())
        {
            string? Get(string key)=>c.TryGetProperty(key,out var p)?p.GetString():null;
            Check(new SessionTitleContext(Get("Path"),Get("Job"),Get("Remote"),Get("Home")).Label()==Get("Expected"),"shared vector "+Get("Expected"));
        }
        Check(new SessionTitleContext(@"C:\Projects\Ion",@"C:\Tools\vim.exe secret").Label()=="Ion · vim.exe","Windows drive and executable");
        Check(SessionTitleContext.Program("\"C:\\Tools\\my app.exe\" --secret")=="my app.exe","quoted program name");
        Check(SessionTitleContext.FromReport("","","",false,true,@"C:\local","PowerShell").Label()=="PowerShell","missing integrated directory uses honest fallback");
        Check(new SessionTitleContext("C:/Users/Steven/",Home:@"C:\Users\Steven").Label()=="~","Windows home normalizes URI separators");
        Check(SessionTitleContext.FromReport("","","\"my app.exe\"",true,true,"","PowerShell").Label()=="my app.exe","reported program with spaces formatted once");
        Check(new SessionTitleContext(@"C:\").Label()==@"C:\","drive root preserved");
        Check(SessionTitleContext.Clean("bad\u001b\u202ename")=="badname","control and bidi filtering");
        var fallback=SessionTitleContext.FromReport("custom title","","",false,false,@"C:\Ion","PowerShell");
        Check(fallback.Label()=="custom title","OSC title fallback");
        var localURI="file://"+Environment.MachineName+"/C:/Projects/Ion";
        var local=SessionTitleContext.FromReport("",localURI,"codex --secret",true,true,@"C:\","PowerShell");
        Check(local.Label()=="Ion · codex","directory and program report");
        var remote=SessionTitleContext.FromReport("",localURI,"",false,true,@"C:\local","SSH prod","prod");
        Check(remote.Label()=="prod" && remote.Path==null,"local directory never substituted for remote");
        var ssh=SessionTitleContext.FromReport("",localURI,"ssh",true,true,@"C:\local","PowerShell");
        Check(ssh.Label()=="ssh","unknown SSH destination hides local directory");
        var actualRemote=SessionTitleContext.FromReport("","file://server/srv/backend","vim secret",true,true,@"C:\local","SSH prod","prod");
        Check(actualRemote.Label()=="prod: backend · vim","managed remote identity and directory");
        foreach(var uri in new[]{"file://host/srv/%0Aevil","file://user:pass@host/srv","file://host/srv?password=x","garbage"})
            Check(SessionTitleContext.FromReport("",uri,"",false,true,@"C:\local","SSH prod","prod").Path==null,"reject invalid remote URI");
        var names=new SessionTitleNames();Guid a=Guid.NewGuid(),b=Guid.NewGuid();
        var ctx=new SessionTitleContext("/work/Ion");
        var labels=names.Labels([(a,ctx),(b,ctx)]);Check(labels[a]=="Ion #1" && labels[b]=="Ion #2","stable duplicate numbers");
        Check(names.Labels([(b,ctx)])[b]=="Ion #2","closing peer does not renumber");
        labels=names.Labels([(a,new("/one/backend")),(b,new("/two/backend"))]);
        Check(labels[a]=="one / backend" && labels[b]=="two / backend","parent directory disambiguation");
        using var terminal=new Terminal();terminal.Feed("\u001b]2;项目\a\u001b]7;"+localURI+"\a\u001b]133;C;cmdline_url=vim\a");
        var m=terminal.Metadata();Check(m.Title=="项目" && m.Pwd==localURI && m.CommandRunning && m.Job=="vim","native metadata round trip");
        terminal.Feed("\u001b]133;D;0\a\u001b]133;A\a");m=terminal.Metadata();Check(m.Title=="" && m.Job=="" && !m.CommandRunning && m.Pwd==localURI,"command finish restores directory context");
        var standard=new ShellProfile();Check(ShellIntegration.Arguments(standard).Contains("-EncodedCommand"),"PowerShell session hook");
        var custom=standard with{Arguments=["-File","my-script.ps1"]};Check(ShellIntegration.Arguments(custom)==custom.Arguments,"custom invocation untouched");
        Check(SessionIdentity.Kind(@"C:\Tools\PWSH.EXE")==SessionKind.PowerShell && SessionIdentity.Kind(@"C:\Windows\cmd.exe")==SessionKind.CommandPrompt,"type uses executable identity");
        Check(SessionIdentity.Kind(@"C:\Tools\custom.exe")==SessionKind.Terminal && SessionIdentity.Kind("cmd.exe",true)==SessionKind.SSH,"remote and unknown type fallback");
        var indicator=new CommandIndicator();indicator.Update(true,1000);
        Check(!indicator.Visible(1299),"short commands do not flash");
        indicator.Update(true,1200);Check(indicator.Visible(1300),"repeated status does not reset delay");
        Check(indicator.Frame(1300)!=indicator.Frame(1400),"activity frame advances independently");
        indicator.Update(false,1500);Check(indicator.Frame(1500)=="" && !indicator.Running,"command finish clears indicator");
        indicator.Update(true,2000);Check(!indicator.Visible(2100),"next command gets its own delay");
        var cmdProfile=new ShellProfile{Executable=LocalShell.Executable(false),Arguments=LocalShell.Arguments(false)};
        string? parentPrompt=Environment.GetEnvironmentVariable("PROMPT");
        try {
            Environment.SetEnvironmentVariable("PROMPT","CUSTOM $P$G");
            var env=ShellIntegration.EnvironmentOverrides(cmdProfile)!;
            Check(env["PROMPT"].StartsWith("$e]9;9;$P$e\\") && env["PROMPT"].EndsWith("CUSTOM $P$G") && Environment.GetEnvironmentVariable("PROMPT")=="CUSTOM $P$G","cmd hook preserves prompt and parent environment");
            Check(ShellIntegration.EnvironmentOverrides(cmdProfile with{Arguments=["/C","echo test"]})==null,"custom cmd startup is not reinterpreted");
        } finally {Environment.SetEnvironmentVariable("PROMPT",parentPrompt);}
        foreach(string path in new[]{@"C:\Projects\中文 & % !",@"\\server\share\folder"})
        {
            using var cmdSurface=new Terminal();cmdSurface.Feed("\u001b]9;9;"+path+"\u001b\\");
            var state=cmdSurface.Metadata();
            Check(state.Pwd==path && SessionTitleContext.FromReport("",state.Pwd,"",false,false,@"C:\","cmd").Path==path,"raw OSC 9 directory remains literal");
            Check(SessionTitleContext.FromReport("",path,"",false,false,@"C:\","SSH prod","prod").Path==null,"raw Windows paths never become remote directories");
        }
        var saved=new WorkspaceState{Title="My task",AutomaticTitle=false};
        Check(JsonSerializer.Deserialize<WorkspaceState>(JsonSerializer.Serialize(saved)) is {Title:"My task",AutomaticTitle:false},"manual override persistence");
    }
}
