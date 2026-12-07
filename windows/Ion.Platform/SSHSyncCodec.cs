using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ion.Platform;

// Matches SSHVaultSync.swift. Body bytes are Foundation sorted-key JSON, not a
// Windows-specific serialization of the local payload. Missing body is a tombstone.
public static class SSHSyncCodec
{
    public const string Provider = "io.mamahuhu.ion.sync.webdav";
    public static JsonObject Empty() => new() { ["version"] = 1, ["entries"] = new JsonObject() };
    internal static void Need(bool value) { if (!value) throw new InvalidDataException("Unsupported or damaged sync data; local data retained."); }
    internal static string Text(JsonNode? n) => n?.GetValue<string>() ?? "";
    internal static string UUID(JsonNode? n) => Guid.Parse(Text(n)).ToString().ToUpperInvariant();
    internal static void Keys(JsonObject obj, params string[] keys) => Need(obj.All(p => keys.Contains(p.Key, StringComparer.Ordinal)));
    public static JsonObject Parse(byte[] bytes)
    {
        Need(bytes.Length <= SSHVaultCrypto.MaximumPayloadBytes);
        var r = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = 64 }); var stack = new Stack<HashSet<string>>();
        while (r.Read()) { if (r.TokenType == JsonTokenType.StartObject) stack.Push(new(StringComparer.Ordinal)); else if (r.TokenType == JsonTokenType.EndObject) stack.Pop(); else if (r.TokenType == JsonTokenType.PropertyName) Need(stack.Peek().Add(r.GetString()!)); }
        return JsonNode.Parse(bytes)!.AsObject();
    }
    public static byte[] Canonical(JsonNode n)
    {
        var b = new StringBuilder(); Emit(b,n); return Encoding.UTF8.GetBytes(b.ToString());
    }
    static void Quote(StringBuilder b, string s)
    {
        b.Append('"');
        foreach(var r in s.EnumerateRunes()) switch(r.Value)
        {
            case 34: b.Append("\\\""); break;
            case 92: b.Append("\\\\"); break;
            case 47: b.Append("\\/"); break;
            case 8: b.Append("\\b"); break;
            case 9: b.Append("\\t"); break;
            case 10: b.Append("\\n"); break;
            case 12: b.Append("\\f"); break;
            case 13: b.Append("\\r"); break;
            default: if(r.Value<32)b.Append("\\u"+r.Value.ToString("x4"));else b.Append(r.ToString());break;
        }
        b.Append('"');
    }
    static void Emit(StringBuilder b, JsonNode? n)
    {
        if(n is JsonObject o){ b.Append('{');bool first=true;foreach(var p in o.OrderBy(p=>p.Key,StringComparer.Ordinal)){if(!first)b.Append(',');first=false;Quote(b,p.Key);b.Append(':');Emit(b,p.Value);}b.Append('}'); }
        else if(n is JsonArray a){b.Append('[');for(int i=0;i<a.Count;i++){if(i>0)b.Append(',');Emit(b,a[i]);}b.Append(']');}
        else if(n==null)b.Append("null");else if(n is JsonValue v && v.TryGetValue<string>(out var s))Quote(b,s);else b.Append(n.ToJsonString());
    }
    public static bool IsWritable(JsonNode? state) => state is JsonObject o && Text(o["backend"]) == Provider;
    internal static void ValidateState(JsonObject s)
    {
        Keys(s,"enabled","backend","account","base","pending","header","lastSuccess","targetID");
        Need(Text(s["backend"]) == Provider && Text(s["account"]).Length is > 0 and <= 256);
        _ = s["enabled"]!.GetValue<bool>(); _ = Guid.Parse(Text(s["targetID"])); Validate(s["base"]!.AsObject());
        if (s["pending"] is {} pending) Validate(pending.AsObject());
        if (s["header"] is {} h) ValidateHeader(h.AsObject());
    }
    internal static JsonObject Header(SSHVaultEnvelope e) => new() { ["id"] = e.Id.ToString().ToUpperInvariant(), ["salt"] = Convert.ToBase64String(e.Salt), ["iterations"] = e.Iterations, ["passwordWrap"] = Convert.ToBase64String(e.PasswordWrap), ["recoveryWrap"] = Convert.ToBase64String(e.RecoveryWrap) };
    internal static SSHVaultEnvelope Envelope(JsonObject h, SSHVaultEnvelope original)
    {
        ValidateHeader(h);
        return original with { Id = Guid.Parse(Text(h["id"])), Salt = Convert.FromBase64String(Text(h["salt"])), Iterations = h["iterations"]!.GetValue<int>(), PasswordWrap = Convert.FromBase64String(Text(h["passwordWrap"])), RecoveryWrap = Convert.FromBase64String(Text(h["recoveryWrap"])) };
    }
    static void ValidateHeader(JsonObject h)
    {
        Keys(h,"id","salt","iterations","passwordWrap","recoveryWrap"); _ = Guid.Parse(Text(h["id"]));
        Need(Convert.FromBase64String(Text(h["salt"])).Length == 16 && h["iterations"]!.GetValue<int>() is >= 100000 and <= 2000000 && Convert.FromBase64String(Text(h["passwordWrap"])).Length == 60 && Convert.FromBase64String(Text(h["recoveryWrap"])).Length == 60);
    }
    public static void Validate(JsonObject doc)
    {
        Keys(doc,"version","entries"); Need(doc["version"]!.GetValue<int>() == 1); var entries = doc["entries"]!.AsObject(); Need(entries.Count <= 50000);
        foreach (var p in entries)
        {
            var parts = p.Key.Split(':'); Need(parts.Length == 2 && parts[0] is "host" or "group" && Guid.TryParse(parts[1], out _) && parts[1] == parts[1].ToUpperInvariant());
            var e = p.Value!.AsObject(); Keys(e,"revision","body","previous"); _ = Guid.Parse(Text(e["revision"]));
            foreach (string field in new[] { "body", "previous" }) if (e[field] != null)
            {
                byte[] bytes = Convert.FromBase64String(Text(e[field])); Need(bytes.Length <= 32768); var body = Parse(bytes); Need(UUID(body["id"]) == parts[1]);
                if (parts[0] == "host")
                {
                    Keys(body,"id","connection","authentication","displayName","groupID","tags","favorite","shareCredentials","password","keyPassphrase");
                    var c = body["connection"]!.AsObject(); Keys(c,"alias","hostname","user","port","identityFile","proxyJump"); Need(Text(c["identityFile"]) == "");
                    var connection = c.Deserialize<SSHConnection>(SSHDocument.Json)!; SSHDocument.ConnectionCheck(connection);
                    Need(Text(body["authentication"]) is "automatic" or "password" or "privateKey" or "agent");
                    bool share = body["shareCredentials"]!.GetValue<bool>(); Need(share || body["password"] == null && body["keyPassphrase"] == null);
                    _ = body["displayName"]!.GetValue<string>(); _ = body["tags"]!.AsArray(); _ = body["favorite"]!.GetValue<bool>();
                }
                else { Keys(body,"id","name","parentID"); Need(Text(body["name"]).Length > 0); }
            }
        }
        Need(Canonical(doc).Length <= SSHVaultCrypto.MaximumPayloadBytes);
    }
    public static Dictionary<string,byte[]> Project(SSHDocument payload)
    {
        var result = new Dictionary<string,byte[]>(StringComparer.Ordinal); var root = payload.Root;
        foreach (var group in root["catalog"]!["groups"]!.AsArray())
        {
            var g = group!.DeepClone().AsObject(); g["id"] = UUID(g["id"]); if (g["parentID"] != null) g["parentID"] = UUID(g["parentID"]); else g.Remove("parentID");
            result.Add("group:" + Text(g["id"]), Canonical(g));
        }
        foreach (var profile in payload.Hosts)
        {
            var record = root["catalog"]!["hosts"]!.AsArray().Single(r => Text(r!["origin"]) == "managed" && Text(r["alias"]) == profile.Connection.Alias)!;
            bool share = profile.SyncCredentials == true;
            var h = new JsonObject { ["id"] = UUID(record["id"]), ["connection"] = JsonSerializer.SerializeToNode(profile.Connection with { IdentityFile = "" },SSHDocument.Json), ["authentication"] = profile.Authentication, ["displayName"] = Text(record["displayName"]), ["tags"] = record["tags"]?.DeepClone() ?? new JsonArray(), ["favorite"] = record["favorite"]?.GetValue<bool>() ?? false, ["shareCredentials"] = share };
            if (record["groupID"] != null) h["groupID"] = UUID(record["groupID"]);
            if (share && profile.Password != null) h["password"] = profile.Password;
            if (share && profile.KeyPassphrase != null) h["keyPassphrase"] = profile.KeyPassphrase;
            result.Add("host:" + Text(h["id"]),Canonical(h));
        }
        return result;
    }
    static JsonObject Entry(byte[]? body, JsonNode? previous = null)
    {
        var e = new JsonObject { ["revision"] = Guid.NewGuid().ToString().ToUpperInvariant() };
        if(body != null)e["body"] = Convert.ToBase64String(body); if(previous != null)e["previous"] = previous.DeepClone(); return e;
    }
    public static JsonObject Stage(Dictionary<string,byte[]> bodies, JsonObject state)
    {
        var local=state["base"]!.DeepClone().AsObject();var entries=local["entries"]!.AsObject();var pending=state["pending"]?["entries"] as JsonObject;
        var ids=entries.Select(p=>p.Key).Union(bodies.Keys).Order(StringComparer.Ordinal).ToArray();var rows=new JsonArray();
        foreach(string id in ids){bodies.TryGetValue(id,out var bytes);rows.Add(new JsonObject{["id"]=id,["base"]=SSHSyncRules.Entry(entries[id]),["pending"]=SSHSyncRules.Entry(pending?[id]),["body"]=SSHSyncRules.Fingerprint(bytes)});}
        var decisions=SSHSyncRules.Decide(rows,true);
        foreach(string id in ids)
        {
            bodies.TryGetValue(id,out var bytes);
            switch(decisions[id])
            {
                case "base":break;
                case "pending":entries[id]=pending![id]!.DeepClone();break;
                case "fresh":entries[id]=Entry(bytes,bytes==null?entries[id]?["body"]:null);break;
                default:throw new InvalidDataException("Unsupported shared stage decision.");
            }
        }
        Validate(local);return local;
    }
    public sealed record MergeResult(JsonObject Document, string[] Conflicts);
    public static MergeResult Merge(JsonObject @base, JsonObject local, JsonObject remote, JsonObject? pending = null, IReadOnlyDictionary<string,bool>? choices = null)
    {
        Validate(@base);Validate(local);Validate(remote);if(pending!=null)Validate(pending);
        var b=@base["entries"]!.AsObject();var l=local["entries"]!.AsObject();var r=remote["entries"]!.AsObject();var result=remote.DeepClone().AsObject();var output=result["entries"]!.AsObject();var conflicts=new List<string>();
        var ids=b.Select(p=>p.Key).Union(l.Select(p=>p.Key)).Union(r.Select(p=>p.Key)).Order(StringComparer.Ordinal).ToArray();var rows=new JsonArray();
        foreach(string id in ids)
        {
            var row=new JsonObject{["id"]=id,["base"]=SSHSyncRules.Entry(b[id]),["local"]=SSHSyncRules.Entry(l[id]),["remote"]=SSHSyncRules.Entry(r[id]),["pending"]=SSHSyncRules.Entry(pending?["entries"]?[id])};
            if(choices?.TryGetValue(id,out bool keep)==true)row["choice"]=keep;rows.Add(row);
        }
        var decisions=SSHSyncRules.Decide(rows,false);
        foreach(string id in ids)
        {
            string side=decisions[id];if(side=="conflict"){conflicts.Add(id);continue;}if(side is not "local" and not "remote")throw new InvalidDataException("Unsupported shared merge decision.");
            JsonNode? chosen=side=="local"?l[id]:r[id];if(chosen==null)output.Remove(id);else output[id]=chosen.DeepClone();
        }
        return new(result,conflicts.ToArray());
    }
    public static SSHDocument Apply(JsonObject doc, SSHDocument original)
    {
        Validate(doc); var result=original.Clone();var root=result.Root; var records=root["catalog"]!["hosts"]!.AsArray();
        var oldRecords=records.Where(r=>Text(r!["origin"])=="managed").ToDictionary(r=>UUID(r!["id"]),r=>r!.DeepClone()); var profiles=original.Hosts.ToDictionary(h=>h.Connection.Alias,StringComparer.Ordinal);
        root["catalog"]!["groups"]=new JsonArray();foreach(var record in records.Where(r=>Text(r!["origin"])=="managed").ToArray())records.Remove(record);root["hosts"]=new JsonArray();
        foreach(var p in doc["entries"]!.AsObject().OrderBy(p=>p.Key,StringComparer.Ordinal))
        {
            if(p.Value?["body"]==null)continue;var shared=Parse(Convert.FromBase64String(Text(p.Value["body"])));
            if(p.Key.StartsWith("group:",StringComparison.Ordinal)){root["catalog"]!["groups"]!.AsArray().Add(shared);continue;}
            var c=shared["connection"]!.Deserialize<SSHConnection>(SSHDocument.Json)!;string auth=Text(shared["authentication"]);bool share=shared["shareCredentials"]!.GetValue<bool>();
            oldRecords.TryGetValue(UUID(shared["id"]),out var old);SSHHost? local=old!=null?profiles.GetValueOrDefault(Text(old["alias"])):null;
            bool same=local!=null && local.Connection.Hostname==c.Hostname && local.Connection.Port==c.Port && local.Connection.User==c.User && local.Connection.ProxyJump==c.ProxyJump && local.Authentication==auth;
            c=c with {IdentityFile=local?.Connection.IdentityFile ?? ""};
            var h=new SSHHost {Connection=c,Authentication=auth,SyncCredentials=share,RequiresKeyBinding=auth=="privateKey" && c.IdentityFile.Length==0,Password=share?shared["password"]?.GetValue<string>():same?local?.Password:null,KeyPassphrase=share?shared["keyPassphrase"]?.GetValue<string>():same?local?.KeyPassphrase:null};
            root["hosts"]!.AsArray().Add(JsonSerializer.SerializeToNode(h,SSHDocument.Json));
            var record=new JsonObject {["id"]=UUID(shared["id"]),["alias"]=c.Alias,["source"]="ion-managed",["origin"]="managed",["displayName"]=shared["displayName"]!.DeepClone(),["tags"]=shared["tags"]!.DeepClone(),["favorite"]=shared["favorite"]!.DeepClone()};
            if(shared["groupID"]!=null)record["groupID"]=shared["groupID"]!.DeepClone();foreach(string field in new[]{"credential","lastConnected"})if(old?[field]!=null)record[field]=old[field]!.DeepClone();records.Add(record);
        }
        var groups=root["catalog"]!["groups"]!.AsArray().Select(g=>UUID(g!["id"])).ToHashSet(StringComparer.Ordinal);
        foreach(var r in records.Where(r=>Text(r!["origin"])=="external"))if(r!["groupID"]!=null && !groups.Contains(UUID(r["groupID"])))r["groupID"]=null;
        Need(!records.GroupBy(r=>Text(r!["alias"]),StringComparer.Ordinal).Any(g=>g.Count()>1));result.Validate();result.ValidateRouting();return result;
    }
}
