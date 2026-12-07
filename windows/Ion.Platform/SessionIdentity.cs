namespace Ion.Platform;

public enum SessionKind { Terminal, PowerShell, CommandPrompt, SSH }
public static class SessionIdentity
{
    public static SessionKind Kind(string executable, bool remote = false)
    {
        if(remote)return SessionKind.SSH;
        string file=System.IO.Path.GetFileName(executable);
        if(file.Equals("powershell.exe",StringComparison.OrdinalIgnoreCase)||file.Equals("pwsh.exe",StringComparison.OrdinalIgnoreCase))return SessionKind.PowerShell;
        return file.Equals("cmd.exe",StringComparison.OrdinalIgnoreCase)?SessionKind.CommandPrompt:SessionKind.Terminal;
    }
    public static string Name(SessionKind kind)=>kind switch {SessionKind.PowerShell=>"PowerShell",SessionKind.CommandPrompt=>"Command Prompt (cmd)",SessionKind.SSH=>"SSH",_=>"Terminal"};
}

// Command lifecycle only: a live interactive shell is not an executing command.
// Monotonic milliseconds make the delay deterministic and independent of wall time.
public sealed class CommandIndicator
{
    public static readonly string[] Frames=["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"];
    long started;
    public bool Running {get;private set;}
    public void Update(bool running,long now) {if(running && !Running)started=now;Running=running;}
    public bool Visible(long now)=>Running && now-started>=300;
    public string Frame(long now)=>Visible(now)?Frames[(int)(((now-started-300)/100)%Frames.Length)]:"";
}
