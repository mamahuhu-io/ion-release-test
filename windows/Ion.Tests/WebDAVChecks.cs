using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Ion.Platform;

static partial class SyncChecks
{
    internal sealed class LoopbackTransport(int port) : IDAVTransport
    {
        readonly HttpClient client=new(new SocketsHttpHandler {AllowAutoRedirect=false,UseCookies=false,UseProxy=false}){Timeout=TimeSpan.FromSeconds(10)};
        public async Task<DAVResponse> Send(HttpRequestMessage request,int limit,CancellationToken token)
        {
            request.RequestUri=new Uri($"http://127.0.0.1:{port}"+request.RequestUri!.PathAndQuery);
            if(request.Headers.TryGetValues("Destination",out var values)){var dest=new Uri(values.Single());request.Headers.Remove("Destination");request.Headers.TryAddWithoutValidation("Destination",$"http://127.0.0.1:{port}"+dest.AbsolutePath);}
            var r=await HTTPSDAVTransport.ReadResponse(client,request,limit,token);
            if(request.Method.Method=="PROPFIND")r=r with {Body=Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(r.Body).Replace($"http://127.0.0.1:{port}","https://127.0.0.1",StringComparison.Ordinal))};return r;
        }
        public void Dispose()=>client.Dispose();
    }
    static WebDAVProfile Profile(string mode)=>new(Guid.NewGuid(),"https://127.0.0.1/", "fixture","/"+mode+"/","development");
    internal static WebDAVClient Client(int port,string mode)=>new(Profile(mode),"synthetic-password",new LoopbackTransport(port));
    public static async Task Reset(int port)
    {
        using var client=new HttpClient(new SocketsHttpHandler{UseProxy=false});using var request=new HttpRequestMessage(new HttpMethod("RESET"),$"http://127.0.0.1:{port}/");request.Headers.Authorization=new System.Net.Http.Headers.AuthenticationHeaderValue("Basic",Convert.ToBase64String(Encoding.UTF8.GetBytes("fixture:synthetic-password")));using var response=await client.SendAsync(request);if(response.StatusCode!=HttpStatusCode.NoContent)throw new Exception("Test fixture reset failed");
    }
    public static async Task Network(int port)
    {
        checks=0;await Reset(port);
        foreach(string bad in new[]{"http://public.invalid/","https://user:secret@public.invalid/","https://public.invalid/../hidden/","https://public.invalid/%2e%2e/hidden/","https://public.invalid/a%2fb/","https://public.invalid/?secret=x"})await Reject(()=>{_ = (Profile("safe") with {Endpoint=bad}).Target();return Task.CompletedTask;},"ambiguous endpoint");
        foreach(string dir in new[]{"/../x","//x","/a\\b","/%41"})await Reject(()=>{_ = (Profile("safe") with{Directory=dir}).Target();return Task.CompletedTask;},"ambiguous directory");
        foreach (string endpoint in new[] { "https://例子.invalid/", "https://public.invalid:0/" })
            await Reject(() => { _ = (Profile("safe") with { Endpoint = endpoint }).Target(); return Task.CompletedTask; },
                "unsupported authority rejected before networking");
        var canonical = Profile("safe") with { Endpoint = "https://DAV.example.test:443/%64av", Directory = "/中文 space/a&b" };
        var target = canonical.Target();
        var equivalent = (canonical with { Id = Guid.NewGuid(), Endpoint = "https://dav.example.test/dav/" }).Target();
        Check(target.Base.AbsoluteUri == "https://dav.example.test/dav/%E4%B8%AD%E6%96%87%20space/a%26b/" &&
            target.Binding == equivalent.Binding && target.Vault == equivalent.Vault,
            "Windows uses the core's canonical path and binding");
        using(var left=Client(port,"revision-a"))using(var right=Client(port,"revision-b"))
        {
            var revision=await left.SaveAsync([1],null);
            await Reject(()=>right.SaveAsync([2],revision),"revision cannot authorize a different target");
            Check(await right.FetchAsync()==null,"target mismatch left remote absent");
        }
        foreach(string mode in new[]{"safe","headerless-put","missing-conflict","raw-validator","nutstore"})
        {
            using var c=Client(port,mode);await c.ProbeAsync();Check(true,"full CAS probe "+mode);byte[] a=Encoding.UTF8.GetBytes("PUBLIC-"+Guid.NewGuid()),b=Encoding.UTF8.GetBytes("PUBLIC-"+Guid.NewGuid());var tag=await c.SaveAsync(a,null);var first=await c.FetchAsync();Check(first!=null && first.Bytes.Span.SequenceEqual(a) && first.ETag==tag.ETag,"create and exact readback "+mode);var changed=await c.SaveAsync(b,tag);Check(changed.ETag!=tag.ETag,"positive changing revision "+mode);await Reject(()=>c.SaveAsync(a,tag),"stale CAS "+mode);Check((await c.FetchAsync())!.Bytes.Span.SequenceEqual(b),"stale write leaves winner "+mode);
        }
        var raceProfile=Profile("cas-race-"+Guid.NewGuid());using(var left=new WebDAVClient(raceProfile,"synthetic-password",new LoopbackTransport(port)))using(var right=new WebDAVClient(raceProfile,"synthetic-password",new LoopbackTransport(port)))
        {
            byte[] a=Encoding.UTF8.GetBytes("PUBLIC-CONCURRENT-A"),b=Encoding.UTF8.GetBytes("PUBLIC-CONCURRENT-B");var initial=await left.SaveAsync([0],null);
            async Task<bool> Save(WebDAVClient client,byte[] bytes){try{await client.SaveAsync(bytes,initial);return true;}catch(SyncFailure e)when(e.Code is "write_locked" or "remote_changed"){return false;}}
            bool[] winners=await Task.WhenAll(Save(left,a),Save(right,b));Check(winners.Count(v=>v)==1,"simultaneous clients with same ETag have exactly one winner");var committed=await left.FetchAsync();Check(committed!.Bytes.Span.SequenceEqual(winners[0]?a:b),"concurrent loser cannot overwrite winner");
        }
        foreach(string mode in new[]{"ignore-conditions","conflict-then-ignore","match-missing","false-existing-conflict","false-missing-conflict","constant-etag","raw-constant","weak","no-etag","changed-readback","not-collection","wrong-href","missing-root","nutstore-no-move","nutstore-overwrites","nutstore-move-loses-source","nutstore-ignore-existing-match","nutstore-move-bad-readback"}){using var c=Client(port,mode);await Reject(()=>c.SaveAsync([1,2,3],null),"unsafe service "+mode);}
        foreach(var pair in new[]{("unauthorized","authentication"),("forbidden","permission"),("quota","quota"),("limited","rate_limited"),("unavailable","service_unavailable"),("redirect","unsupported")})
        {using var c=Client(port,pair.Item1);try{await c.FetchAsync();throw new Exception("accepted status");}catch(SyncFailure e){Check(e.Code==pair.Item2 && (pair.Item1!="limited" || e.RetryAfter==7),"sanitized classified error "+pair.Item1);}}
        using(var c=Client(port,"delay")){using var cancel=new CancellationTokenSource(100);await Reject(()=>c.FetchAsync(cancel.Token),"network cancellation");}
        using(var c=Client(port,"drop-after-save")){await Reject(()=>c.SaveAsync([9,8,7],null),"unknown write result");Check((await c.FetchAsync())!.Bytes.Span.SequenceEqual(new byte[]{9,8,7}),"unknown write really committed");}
        using(var c=new WebDAVClient(Profile("safe") with{Endpoint=$"https://127.0.0.1:{port}/"},"synthetic-password")){await Reject(()=>c.FetchAsync(),"production transport rejects plain HTTP peer over TLS");}
        using(var c=new WebDAVClient(Profile("safe") with{Endpoint=$"https://127.0.0.1:{port+1}/"},"synthetic-password")){try{await c.FetchAsync();throw new Exception("accepted self-signed certificate");}catch(SyncFailure e){Check(e.Code=="tls","production rejects untrusted self-signed TLS certificate");}}
        Console.WriteLine($"PASS W5b {checks} network checks");
    }
}
