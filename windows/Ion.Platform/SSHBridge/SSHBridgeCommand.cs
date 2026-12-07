using System.Diagnostics;

namespace Ion.Platform.SSHBridge;

public static class SSHBridgeCommand
{
    public static SSHBridgeTarget? ManagedTarget(string[] arguments)
    {
        if(arguments.FirstOrDefault()!="--ion-vault")return null;
        if(arguments.Length!=2)throw new ArgumentException("Usage: ssh --ion-vault <saved-alias>");
        var target=new SSHBridgeTarget("vault",arguments[1]);target.Validate();return target;
    }
    public static SSHBridgeTarget? AutomaticTarget(string[] arguments,SSHExternalResolution resolved)
    {
        if(resolved.Target==null||resolved.HasExplicitHost||arguments.Length!=1||arguments[0]!=resolved.Target.Alias)return resolved.Target;
        try{SSHDocument.ConnectionCheck(new(){Alias=arguments[0],Hostname="validation-only"});return new("auto",arguments[0]){Arguments=arguments.ToArray()};}catch(InvalidDataException){return resolved.Target;}
    }
    public static async Task<int> Native(string[] arguments,string? executable)
    {
        if(string.IsNullOrWhiteSpace(executable)||!Path.IsPathFullyQualified(executable)||!Path.GetFileName(executable).Equals("ssh.exe",StringComparison.OrdinalIgnoreCase)||!File.Exists(executable))
            throw new FileNotFoundException("Native ssh.exe unavailable. Use ssh --ion-vault <saved-alias> for Ion connections.");
        var start=new ProcessStartInfo(executable){UseShellExecute=false};
        foreach(string argument in arguments)start.ArgumentList.Add(argument);
        // Both native processes receive console Ctrl+C. The forwarding helper
        // waits for ssh.exe rather than exiting before its child has handled it.
        ConsoleCancelEventHandler cancel=(_,e)=>e.Cancel=true;
        Console.CancelKeyPress+=cancel;
        try{using var process=Process.Start(start)??throw new IOException("Cannot start native SSH.");await process.WaitForExitAsync().ConfigureAwait(false);return process.ExitCode;}
        finally{Console.CancelKeyPress-=cancel;}
    }
}
