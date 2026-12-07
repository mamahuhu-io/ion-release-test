using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Ion.Platform;

static partial class SyncChecks
{
    static int checks;
    static void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS W5 "+name);}
    static async Task Reject(Func<Task> work,string name){try{await work();}catch(Exception e) when(e is SyncFailure or InvalidDataException or FormatException or OperationCanceledException or System.Security.Cryptography.CryptographicException){Check(true,"reject "+name);return;}throw new Exception("Accepted "+name);}
    public static void Models(string folder)
    {
        foreach(var v in JsonNode.Parse(File.ReadAllBytes(Path.Combine(folder,"swift-merges.json")))!.AsArray())
        {var result=SSHSyncCodec.Merge(v!["base"]!.AsObject(),v["local"]!.AsObject(),v["remote"]!.AsObject(),v["pending"] as JsonObject,v["choices"]!.AsObject().ToDictionary(p=>p.Key,p=>p.Value!.GetValue<bool>()));Check(JsonNode.DeepEquals(result.Document,v["expected"]) && result.Conflicts.SequenceEqual(v["conflicts"]!.AsArray().Select(n=>n!.GetValue<string>())),"actual Swift merge vector");}
        var payload=SSHDocument.Parse(File.ReadAllBytes(Path.Combine(folder,"payload.json")));var expected=SSHSyncCodec.Parse(File.ReadAllBytes(Path.Combine(folder,"swift-sync.json")));
        var state=new JsonObject {["base"]=SSHSyncCodec.Empty()};var bodies=SSHSyncCodec.Project(payload);
        foreach(var p in bodies)Check(Convert.FromBase64String(SSHSyncCodec.Text(expected["entries"]![p.Key]!["body"])).SequenceEqual(p.Value),"byte-exact actual Swift projection "+p.Key);
        string projected=Encoding.UTF8.GetString(bodies.Values.Single());Check(!projected.Contains("PRIVATE") && !projected.Contains("LOCAL-ONLY") && !projected.Contains("migration"),"private path and non-opt-in secrets excluded");
        var shared=payload.Clone();shared.Upsert(payload.Hosts.Single() with{SyncCredentials=true});string sharedText=Encoding.UTF8.GetString(SSHSyncCodec.Project(shared).Values.Single());Check(sharedText.Contains("LOCAL-ONLY-PASSWORD") && !sharedText.Contains("PRIVATE/key"),"explicit credential opt-in still excludes private key path");
        var staged=SSHSyncCodec.Stage(bodies,state);var baseline=staged.DeepClone().AsObject();state["base"]=baseline.DeepClone();
        var deleted=SSHSyncCodec.Stage(new(),state);Check(deleted["entries"]![bodies.Keys.Single()]!["body"]==null && deleted["entries"]![bodies.Keys.Single()]!["previous"]!=null,"durable deletion retains previous body");
        var local=staged.DeepClone().AsObject();string id=bodies.Keys.Single();local["entries"]![id]!["revision"]=Guid.NewGuid().ToString();
        var other=staged.DeepClone().AsObject();other["entries"]![id]!["revision"]=Guid.NewGuid().ToString();
        Check(SSHSyncCodec.Merge(baseline,deleted,other).Conflicts.Length==1,"concurrent delete-edit conflict");
        Check(SSHSyncCodec.Merge(baseline,deleted,other,choices:new Dictionary<string,bool>{{id,true}}).Document["entries"]![id]!["body"]==null,"explicit deletion choice");
        Check(SSHSyncCodec.Merge(SSHSyncCodec.Empty(),deleted,baseline,baseline).Conflicts.Length==0,"unknown committed pending is ancestor of later deletion");
        state["pending"]=deleted.DeepClone();Check(JsonNode.DeepEquals(SSHSyncCodec.Stage(new(),state),deleted),"pending revisions reused across retry");
        Check(SSHSyncCodec.Apply(expected,payload).Hosts.Single().Password=="LOCAL-ONLY-PASSWORD","same destination retains local credential");
        var remote=expected.DeepClone().AsObject();var body=SSHSyncCodec.Parse(bodies[id]);body["connection"]!["hostname"]="changed.invalid";remote["entries"]![id]!["body"]=Convert.ToBase64String(SSHSyncCodec.Canonical(body));Check(SSHSyncCodec.Apply(remote,payload).Hosts.Single().Password==null,"changed destination drops local credential");
        var env=SSHVaultCrypto.Decode(File.ReadAllBytes(Path.Combine(folder,"swift-cloud.json")));using var key=SSHVaultCrypto.Unlock(env,"PUBLIC-sync-password");byte[] cloud=SSHVaultCrypto.OpenSync(env,key);Check(JsonNode.DeepEquals(SSHSyncCodec.Parse(cloud),expected),"actual Swift cloud-sync AAD decrypts on Windows");
        byte[] exported=SSHVaultCrypto.Encode(SSHVaultCrypto.SealSync(env,key,SSHSyncCodec.Canonical(staged)));File.WriteAllBytes(Path.Combine(folder,"windows-cloud.json"),exported);
        bool wrongAAD=false;try{SSHVaultCrypto.DecryptPayload(env,key);}catch(System.Security.Cryptography.CryptographicException){wrongAAD=true;}Check(wrongAAD,"cloud-sync and local payload AAD isolated");
        Console.WriteLine($"PASS W5a {checks} model/interop checks");
    }
}
