using System.Diagnostics;
using System.Text.Json;
using Ion.NativeBridge;
using Ion.Platform;
using Ion.Platform.SSHBridge;

static class SSHBridgeCommandChecks
{
    static int checks;
    static void Check(bool condition,string label){if(!condition)throw new Exception(label);checks++;Console.WriteLine("PASS P2a "+label);}
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Fresh result directory required.");Directory.CreateDirectory(root);
        Check(SSHBridgeCommand.ManagedTarget(["user@host"])==null,"plain SSH stays native before context access");
        Check(SSHBridgeCommand.ManagedTarget(["-V"])==null,"native version option stays native");
        Check(SSHBridgeCommand.ManagedTarget(["host","echo","--ion-vault"])==null,"remote command arguments are not reinterpreted");
        Check(SSHBridgeCommand.ManagedTarget(["--ion-vault","fixture"])==new SSHBridgeTarget("vault","fixture"),"explicit vault target preserves source");
        foreach(var arguments in new[]{new[]{"--ion-vault"},new[]{"--ion-vault","fixture","extra"},new[]{"--ion-vault",""}})
        {bool rejected=false;try{SSHBridgeCommand.ManagedTarget(arguments);}catch(Exception ex)when(ex is ArgumentException or InvalidDataException){rejected=true;}Check(rejected,"malformed explicit target fails without native fallback");}
        string helper=Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe"),native=Path.Combine(AppContext.BaseDirectory,"ssh.exe");
        if(File.Exists(native))throw new IOException("Test native SSH path already exists.");
        File.Copy(Environment.ProcessPath!,native);
        try
        {
            var start=new ProcessStartInfo(helper){UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true};
            start.Environment["ION_SSH_NATIVE_PATH"]=native;
            foreach(string key in new[]{"ION_SSH_BRIDGE_PIPE","ION_SSH_BRIDGE_PANE","ION_SSH_BRIDGE_CAPABILITY","ION_SSH_BRIDGE_HOST"})start.Environment.Remove(key);
            string[] arguments=["--p2-native-echo","hello world","","中文😀","quote\"value",@"C:\ends with slash\","$(not-a-command)"];
            foreach(string argument in arguments)start.ArgumentList.Add(argument);
            using var process=Process.Start(start)!;string output=await process.StandardOutput.ReadToEndAsync();string error=await process.StandardError.ReadToEndAsync();await process.WaitForExitAsync();
            Check(process.ExitCode==17 && JsonSerializer.Deserialize<string[]>(output)!.SequenceEqual(arguments.Skip(1)) && error.Length==0,"native fallback preserves argv, inherited stdout and exit code without bridge context");
            var ordinary=new ProcessStartInfo(helper){UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true};
            ordinary.Environment["ION_SSH_NATIVE_PATH"]=native;ordinary.Environment["ION_SSH_BRIDGE_PIPE"]="invalid-must-not-read";
            string[] ordinaryArgs=["-p","2222","fixture"];foreach(string arg in ordinaryArgs)ordinary.ArgumentList.Add(arg);
            using var bypass=Process.Start(ordinary)!;string original=await bypass.StandardOutput.ReadToEndAsync();await bypass.WaitForExitAsync();
            Check(bypass.ExitCode==17 && JsonSerializer.Deserialize<string[]>(original)!.SequenceEqual(ordinaryArgs),"redirected supported syntax bypasses managed context and preserves argv");
            var piped=new ProcessStartInfo(helper){UseShellExecute=false,RedirectStandardInput=true,RedirectStandardOutput=true,RedirectStandardError=true};
            piped.StandardInputEncoding=new System.Text.UTF8Encoding(false);piped.StandardOutputEncoding=System.Text.Encoding.UTF8;
            piped.Environment["ION_SSH_NATIVE_PATH"]=native;piped.ArgumentList.Add("--p2-native-stdin");
            using var pipeline=Process.Start(piped)!;const string input="PUBLIC pipeline 中文😀\n";await pipeline.StandardInput.WriteAsync(input);pipeline.StandardInput.Close();
            string pipedOutput=await pipeline.StandardOutput.ReadToEndAsync();await pipeline.WaitForExitAsync();
            Check(pipeline.ExitCode==19 && pipedOutput==input,"native fallback preserves redirected stdin and stdout");
        }
        finally{File.Delete(native);}
        var profile=new ShellProfile{Executable=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"WindowsPowerShell","v1.0","powershell.exe"),Arguments=["-NoLogo","-NoProfile"],Directory=root};
        Check(ShellIntegration.CanBridge(profile),"interactive PowerShell eligible");
        Check(!ShellIntegration.CanBridge(profile with{Arguments=["-File","custom.ps1"]}),"custom launch mode remains untouched");
        using var context=new RemoteFileContext();
        await using var broker=new SSHBridgeRegistration(context,helper,_=>false,(_,_)=>throw new Exception("Must not authenticate"));
        using var terminal=new Terminal(140,28);
        terminal.Start(profile.Executable,ShellIntegration.Arguments(profile),root,ShellIntegration.BridgeEnvironment(profile,broker.Endpoint,helper));
        string Text(){terminal.Poll();return string.Join("\n",terminal.ReadFrame().Cells.GroupBy(c=>c.Y).OrderBy(g=>g.Key).Select(g=>string.Concat(g.OrderBy(c=>c.X).Select(c=>c.Text))));}
        async Task Wait(string marker)
        {var until=DateTime.UtcNow.AddSeconds(15);while(DateTime.UtcNow<until){if(Text().Contains(marker))return;await Task.Delay(30);}File.WriteAllText(Path.Combine(root,"failure.txt"),Text());throw new TimeoutException(marker);}
        void Command(string value){terminal.Input(new{kind="key",text=value});terminal.Input(new{key="enter"});}
        await Wait("PS ");
        Command("Write-Host ('ALIAS_' + (Get-Command ssh).CommandType + '_' + (Get-Command 'ion-ssh').CommandType)");await Wait("ALIAS_Alias_Alias");
        Check(true,"session script installs native executable aliases");
        Command("ssh -V; Write-Host ('NATIVE_' + 'RETURN=' + $LASTEXITCODE)");await Wait("NATIVE_RETURN=0");
        Check(context.Current==null && Text().Contains("OpenSSH",StringComparison.Ordinal),"native ssh -V stderr reaches terminal without authenticating or binding files");
        // Loading the same integration script after a custom function must preserve it.
        using var custom=new Terminal(140,28);
        string customScript="function global:ssh { 'CUSTOM_' + 'PRESERVED' };"+System.Text.Encoding.Unicode.GetString(Convert.FromBase64String(ShellIntegration.Arguments(profile)[^1]));
        custom.Start(profile.Executable,["-NoLogo","-NoProfile","-NoExit","-EncodedCommand",Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(customScript))],root,ShellIntegration.BridgeEnvironment(profile,broker.Endpoint,helper));
        var clock=Stopwatch.StartNew();bool preserved=false;
        while(clock.Elapsed<TimeSpan.FromSeconds(15))
        {
            custom.Poll();var frame=custom.ReadFrame();string text=string.Concat(frame.Cells.Select(c=>c.Text));
            if(text.Contains("PS ")){custom.Input(new{kind="key",text="ssh"});custom.Input(new{key="enter"});break;}await Task.Delay(30);
        }
        clock.Restart();while(clock.Elapsed<TimeSpan.FromSeconds(10)){custom.Poll();if(string.Concat(custom.ReadFrame().Cells.Select(c=>c.Text)).Contains("CUSTOM_PRESERVED")){preserved=true;break;}await Task.Delay(30);}
        Check(preserved,"existing user ssh function is preserved");
        File.WriteAllText(Path.Combine(root,"frame.txt"),Text());
        Console.WriteLine($"PASS P2a {checks} checks");
    }
}
