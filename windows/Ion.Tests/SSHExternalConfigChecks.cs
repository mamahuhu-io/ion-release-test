using System.Diagnostics;
using Ion.Platform.SSHBridge;

static class SSHExternalConfigChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Fresh test directory required.");
        Directory.CreateDirectory(Path.Combine(root,".ssh"));string config=Path.Combine(root,".ssh","config"),system=Path.Combine(root,"system_config"),key=Path.Combine(root,".ssh","key with space");File.WriteAllText(key,"PUBLIC TEST PLACEHOLDER");
        int checks=0;
        void Check(bool condition,string label){if(!condition)throw new Exception(label);checks++;Console.WriteLine("PASS P3 "+label);}
        SSHExternalResolution Resolve(string[] args,string text="",string global="")
        {File.WriteAllText(config,text);File.WriteAllText(system,global);return SSHExternalConfig.Resolve(args,root,system);}
        var plain=Resolve(["user@example.test"]);Check(plain.Target?.Source=="openssh" && plain.Route.Single().Connection.User=="user","plain destination has external identity");
        string basic=$"Host A2\n HostName=127.0.0.1\n User fixture\n Port 22332\n IdentityFile \"{key}\"\n PreferredAuthentications publickey\n IdentitiesOnly yes\nHost *\n Port 22\n";
        var alias=Resolve(["A2"],basic);Check(alias.Target?.Alias=="A2" && alias.Route.Single().Connection.Hostname=="127.0.0.1" && alias.Route[0].Connection.Port==22332 && alias.Route[0].Authentication=="privateKey","A2 key-only config and first-value defaults");
        var overridden=Resolve(["-p","2222","-lother","A2"],basic);Check(overridden.Route.Single().Connection.Port==2222 && overridden.Route[0].Connection.User=="other","command flags override configuration");
        Check(Resolve(["-l","first","last@A2"],basic).Route.Single().Connection.User=="last","destination user wins over login option");
        Check(Resolve(["A2"],"Host A* !A3\n User matched\nHost *\n Port 2200\n","Host *\nUser system\nPort 22").Route.Single().Connection is {User:"matched",Port:2200},"wildcards and user-before-system priority");
        Check(Resolve(["A3"],"Host A* !A3\n User wrong\nHost A3\n User right").Route.Single().Connection.User=="right","negated Host pattern excludes block");
        Check(Resolve(["A2"],"Host other\n ProxyCommand forbidden\nHost A2\n HostName target").Target!=null,"inactive unsupported directive does not disable supported host");
        Check(Resolve(["-i",key,"A2"]).Route.Single().Connection.IdentityFile==key,"single explicit identity supported");
        Check(Resolve(["A2"],"Host A2\nIdentityFile ~/.ssh/key with space").Target==null,"unquoted path spaces fall back");
        Check(Resolve(["A2"],"Host A2\nIdentityFile \"~/.ssh/key with space\"").Route.Single().Connection.IdentityFile==key,"quoted tilde identity resolves");
        Check(Resolve(["A2"],"Host A2\nPreferredAuthentications password").Route.Single().Authentication=="password","password-only policy does not attempt keys");
        Check(Resolve(["A2"],"Host A2\nUser 'quoted'").Target==null,"unimplemented single-quote grammar stays native");
        var jump=Resolve(["-J","jumpuser@jump:2223","A2"],"Host jump\nHostName localhost\nHost A2\nHostName target");
        Check(jump.Route.Length==2 && jump.Route[0].Connection is {Hostname:"localhost",User:"jumpuser",Port:2223} && jump.Route[1].Connection.Alias=="A2","jump route resolves external aliases");
        Check(Resolve(["A2"],"Host A2\nProxyJump jump\nHost jump\nProxyJump A2").Target==null,"jump cycle falls back before connection");
        foreach(string directive in new[]{"Include extra","ProxyCommand command","Match exec command","LocalForward 80 localhost:80","RemoteCommand uptime","StrictHostKeyChecking no","UserKnownHostsFile other","ForwardAgent yes","IdentityAgent other","CertificateFile cert","IdentityFile %d/key","IdentitiesOnly yes","PreferredAuthentications keyboard-interactive","CanonicalizeHostname yes"})
            Check(Resolve(["A2"],"Host A2\n"+directive).Target==null,"native fallback: "+directive.Split(' ')[0]);
        foreach(string[] args in new[]{new[]{"A2","uptime"},new[]{"-N","A2"},new[]{"-T","A2"},new[]{"-V"},new[]{"-o","User=x","A2"},new[]{"-F","relative-config","A2"},new[]{"-p0","A2"},new[]{"-p","x","A2"},new[]{"ssh://A2"},new[]{"-p22","-p23","A2"},new[]{"--ion-vault","A2"}})
            Check(Resolve(args).Target==null,"unsupported invocation remains native: "+args[0]);
        Check(Resolve(["A2"],$"IdentityFile \"{key}\"\nIdentityFile \"{key}\"").Target==null,"additive identities are not silently reduced");
        File.WriteAllText(key+"-cert.pub","PUBLIC TEST CERT");Check(Resolve(["-i",key,"A2"]).Target==null,"implicit certificate stays native");File.Delete(key+"-cert.pub");
        Check(Resolve(["A2"],"User \"unterminated").Target==null,"malformed quoting stays native");
        Check(Resolve(["A2"],"Host A2\nUser=fixture # comment").Route.Single().Connection.User=="fixture","equals separator and comments");
        Check(Resolve(["A2"],"Host A2\nUser = fixture").Route.Single().Connection.User=="fixture","spaced equals separator");
        File.WriteAllText(Path.Combine(root,".ssh","id_ed25519"),"PUBLIC TEST KEY");Check(Resolve(["A2"]).Route.Single().Connection.IdentityFile.EndsWith("id_ed25519"),"single existing default identity selected");
        File.WriteAllText(Path.Combine(root,".ssh","id_rsa"),"PUBLIC TEST KEY");Check(Resolve(["A2"]).Target==null,"multiple default identities stay native");
        File.Delete(Path.Combine(root,".ssh","id_rsa"));File.Delete(Path.Combine(root,".ssh","id_ed25519"));
        File.WriteAllText(config,basic);
        Check(SSHExternalConfig.Resolve(["-F",config,"A2"],root,system).Route.Single().Connection.Port==22332,"explicit config file skips system configuration");
        Check(SSHExternalConfig.Resolve(["-F","none","A2"],root,system).Route.Single().Connection.Hostname=="A2","explicit none skips both configurations");
        // Differential proof uses only our fixed config (no Match/Include/commands).
        File.WriteAllText(config,basic);
        var start=new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"OpenSSH","ssh.exe")){UseShellExecute=false,RedirectStandardInput=true,RedirectStandardOutput=true,RedirectStandardError=true};
        foreach(string arg in new[]{"-G","-F",config,"-p","2222","-lother","A2"})start.ArgumentList.Add(arg);
        using var native=Process.Start(start)!;native.StandardInput.Close();
        var stdout=native.StandardOutput.ReadToEndAsync();var stderr=native.StandardError.ReadToEndAsync();
        try{await native.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(20));}catch{native.Kill(true);throw;}
        string output=await stdout;string error=await stderr;
        var nativeFields=output.Split('\n').Where(l=>l.Contains(' ')).Select(l=>l.TrimEnd('\r').Split(' ',2)).GroupBy(p=>p[0]).ToDictionary(g=>g.Key,g=>g.First()[1]);
        Check(native.ExitCode==0 && nativeFields["hostname"]==overridden.Route[0].Connection.Hostname && nativeFields["user"]==overridden.Route[0].Connection.User && nativeFields["port"]=="2222" && nativeFields["identityfile"]==key,"fixed supported config agrees with real Windows OpenSSH -G");
        Console.WriteLine($"PASS P3 {checks} checks");
    }
}
