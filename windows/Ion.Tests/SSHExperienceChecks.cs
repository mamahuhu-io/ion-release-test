using Ion.Platform;
using Ion.Platform.SSHBridge;
using System.Net.Sockets;
using System.Text.Json;
static class SSHExperienceChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Fresh directory required.");Directory.CreateDirectory(root);int checks=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS SSH_UX "+name);}
        string home=Path.Combine(root,"home"),system=Path.Combine(root,"no-system"),config=Path.Combine(home,".ssh","config");Directory.CreateDirectory(Path.GetDirectoryName(config)!);
        SSHExternalResolution Resolve(string[] args)=>SSHExternalConfig.Resolve(args,home,system);
        Check(SSHBridgeCommand.AutomaticTarget(["A3"],Resolve(["A3"])) is{Source:"auto",Alias:"A3"},"bare alias can query host-side vault");File.WriteAllText(config,"Host *\n User fixture\n");Check(SSHBridgeCommand.AutomaticTarget(["A3"],Resolve(["A3"])) is{Source:"auto"},"wildcard defaults do not claim encrypted aliases");
        File.WriteAllText(config,"Host A3\n HostName external.invalid\n");Check(Resolve(["A3"]).HasExplicitHost&&SSHBridgeCommand.AutomaticTarget(["A3"],Resolve(["A3"])) is{Source:"openssh"},"explicit external declaration keeps priority");
        File.WriteAllText(config,"Host A* !A3\n HostName external.invalid\n");Check(!Resolve(["A3"]).HasExplicitHost&&Resolve(["A2"]).HasExplicitHost,"matching patterns and exclusions preserve OpenSSH semantics");File.WriteAllText(config,"Host *\n User fixture\n");Check(SSHBridgeCommand.AutomaticTarget(["-p","2222","A3"],Resolve(["-p","2222","A3"])) is{Source:"openssh"},"option-bearing invocation preserves existing route");Check(SSHBridgeCommand.AutomaticTarget(["A3","echo"],Resolve(["A3","echo"]))==null,"remote commands retain native fallback");
        File.WriteAllText(config,"Include other\n");Check(SSHBridgeCommand.AutomaticTarget(["A3"],Resolve(["A3"]))==null,"unsupported configuration cannot fall through to vault");Check(SSHBridgeCommand.ManagedTarget(["--ion-vault","A3"]) is{Source:"vault",Arguments:null},"explicit vault escape is independent of external config");
        var target=new SSHBridgeTarget("auto","A3"){Arguments=["A3"]};target.Validate();target.Resolved=new("vault","A3");Check(!JsonSerializer.Serialize(target).Contains("Resolved"),"host resolution is not helper-supplied IPC data");bool rejected=false;try{(target with{Arguments=["A2"]}).Validate();}catch(InvalidDataException){rejected=true;}Check(rejected,"automatic IPC alias must match original argv");
        foreach(var (error,code) in new[]{(SocketError.HostNotFound,"dns"),(SocketError.NoData,"dns"),(SocketError.ConnectionRefused,"refused"),(SocketError.TimedOut,"timeout"),(SocketError.NetworkUnreachable,"network")})
        {var issue=SSHConnectionErrors.Describe(new IOException("PUBLIC-NOT-TO-DISPLAY",new SocketException((int)error)),"A3");Check(issue.Code==code&&issue.Title("en-US")=="SSH connection failed"&&!issue.Message("en-US").Contains("PUBLIC-NOT-TO-DISPLAY"),"language-independent socket category "+error);Check(issue.Message("zh-CN")!=issue.Message("en-US"),"authored bilingual socket message "+error);}
        Check(SSHConnectionErrors.Describe(new IOException("outer",new OperationCanceledException()),"A3").Code=="cancelled","wrapped cancellation stays cancellation");Check(SSHConnectionErrors.Describe(new Exception("PRIVATE-CREDENTIAL"),"A3").Message("en-US").Contains("PRIVATE-CREDENTIAL")==false,"unknown failure does not leak raw exception text");
        foreach(string code in new[]{"authentication","key_binding","host_key","configuration"})Check(SSHConnectionErrors.Describe(new SSHConnectionFailure(code),"A3").Code==code,"typed failure "+code);
        using var vault=new SSHVaultService(new AppPaths(Path.Combine(root,"vault")));await vault.CreateAsync("PUBLIC-SSH-UX-PASSWORD");await vault.EditAsync(d=>d.Upsert(new(){Connection=new(){Alias="A3",Hostname="example.invalid"},Authentication="password",Password="PRIVATE-PASSWORD",KeyPassphrase="PRIVATE-PHRASE"}));var before=await vault.BackupAsync();var catalog=await vault.CatalogAsync();Check(catalog.Entries.Single() is{HasPassword:true,HasPassphrase:true},"editor gets presence flags without credential values");Check(!JsonSerializer.Serialize(catalog).Contains("PRIVATE-"),"presence projection remains secret-free");var after=await vault.BackupAsync();Check(before.SequenceEqual(after),"presence flags do not mutate encrypted payload");Console.WriteLine($"SSH_EXPERIENCE_CHECKS={checks}");
    }
}
