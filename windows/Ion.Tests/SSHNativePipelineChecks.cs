using Ion.NativeBridge;
using Ion.Platform;
using Ion.Platform.SSHBridge;

static class SSHNativePipelineChecks
{
    public static async Task Run(string root,string config)
    {
        if(Directory.Exists(root))throw new IOException("Fresh result directory required.");Directory.CreateDirectory(root);
        bool passed=true;
        foreach(string executable in new[]{"ssh.exe","ssh"})
        {
            using var context=new RemoteFileContext();
            await using var broker=new SSHBridgeRegistration(context,Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe"),_=>false,(_,_)=>throw new Exception("No authentication expected"));
            using var terminal=new Terminal(160,40);
            var profile=new ShellProfile{Executable=LocalShell.Executable(true),Arguments=["-NoLogo","-NoProfile"],Directory=root};
            terminal.Start(profile.Executable,ShellIntegration.Arguments(profile),root,ShellIntegration.BridgeEnvironment(profile,broker.Endpoint,Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe")));
            string Frame(){terminal.Poll();return string.Join("\n",terminal.ReadFrame().Cells.GroupBy(c=>c.Y).OrderBy(g=>g.Key).Select(g=>string.Concat(g.OrderBy(c=>c.X).Select(c=>c.Text))));}
            var until=DateTime.UtcNow.AddSeconds(40);while(DateTime.UtcNow<until&&!Frame().Contains("PS "))await Task.Delay(50);
            string command=$"{executable} -F '{config}' fixture ion-p3-native-check | Out-String | Write-Host; Write-Host ('DIAG_'+'LAST='+$LASTEXITCODE)";
            terminal.Input(new{kind="key",text=command});terminal.Input(new{key="enter"});
            until=DateTime.UtcNow.AddSeconds(30);string frame="";
            while(DateTime.UtcNow<until){frame=Frame();if(frame.Contains("DIAG_LAST="))break;await Task.Delay(50);}
            File.WriteAllText(Path.Combine(root,executable+"-frame.txt"),frame);
            passed&=frame.Contains("DIAG_LAST=23");
            Console.WriteLine(executable+": "+(frame.Contains("DIAG_LAST=23")?"PASS":frame.Contains("DIAG_LAST=")?"WRONG EXIT":"TIMEOUT"));
        }
        if(!passed)throw new IOException("Native pipeline parity failed; inspect captured frames.");
    }
}
