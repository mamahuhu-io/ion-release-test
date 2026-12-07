using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ion.Platform;

public sealed record SSHConnection
{
    public string Alias { get; init; } = "";
    public string Hostname { get; init; } = "";
    public string User { get; init; } = "";
    public int Port { get; init; } = 22;
    public string IdentityFile { get; init; } = "";
    public string ProxyJump { get; init; } = "";
}
public sealed record SSHHost
{
    public SSHConnection Connection { get; init; } = new();
    public string Authentication { get; init; } = "automatic";
    public string? Password { get; init; }
    public string? KeyPassphrase { get; init; }
    public bool? SyncCredentials { get; init; }
    public bool? RequiresKeyBinding { get; init; }
}
public static class ProductPolicy
{
    [DllImport("ion-product-core.dll", CallingConvention = CallingConvention.Cdecl)] static extern int ion_product_validate(byte[] bytes, nuint size, byte[] error, nuint capacity, out nuint written);
    public static void Validate(object projection)
    {
        byte[] data = JsonSerializer.SerializeToUtf8Bytes(projection), error = new byte[128];
        int rc = ion_product_validate(data, (nuint)data.Length, error, (nuint)error.Length, out var written);
        if (rc != 0) throw new InvalidDataException("Host graph rejected: " + (written <= (nuint)error.Length ? Encoding.UTF8.GetString(error, 0, (int)written) : "invalid model"));
    }
}
public sealed record SSHGroupChoice(Guid Id,string Name,Guid? ParentId,string PathName);
public sealed class SSHDocument
{
    public static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, MaxDepth = 64 };
    readonly JsonObject root;
    internal JsonObject Root => root;
    public bool ReadOnly => root["sync"] != null && !SSHSyncCodec.IsWritable(root["sync"]);
    public SSHDocument() : this(new JsonObject { ["catalog"] = new JsonObject { ["version"] = 1, ["id"] = Guid.NewGuid().ToString(), ["groups"] = new JsonArray(), ["hosts"] = new JsonArray(), ["deviceBindings"] = new JsonArray(), ["migratedLegacyPreferences"] = false }, ["hosts"] = new JsonArray(), ["migrationArchive"] = new JsonObject() }) { }
    SSHDocument(JsonObject value) { root = value; Validate(); }
    public SSHDocument Clone() => new((JsonObject)root.DeepClone());
    public static SSHDocument Parse(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length > SSHVaultCrypto.MaximumEnvelopeBytes) throw new InvalidDataException("Payload too large.");
        var reader = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = 64 });
        var names = new Stack<HashSet<string>>();
        while (reader.Read())
        {
            if (reader.TokenType == JsonTokenType.StartObject) names.Push(new(StringComparer.Ordinal));
            else if (reader.TokenType == JsonTokenType.EndObject) names.Pop();
            else if (reader.TokenType == JsonTokenType.PropertyName && !names.Peek().Add(reader.GetString()!)) throw new InvalidDataException("Duplicate payload property.");
        }
        return new(JsonNode.Parse(bytes)?.AsObject() ?? throw new InvalidDataException("Missing payload."));
    }
    public byte[] Encode() { Validate(); return JsonSerializer.SerializeToUtf8Bytes(root, Json); }
    static JsonArray Array(JsonNode? value) => value as JsonArray ?? throw new InvalidDataException("Missing model array.");
    static string Text(JsonNode? value) => value?.GetValue<string>() ?? "";
    static int Count(string s) => new StringInfo(s).LengthInTextElements;
    static Guid Id(JsonNode? value) => Guid.TryParse(Text(value), out var id) ? id : throw new InvalidDataException("Invalid UUID.");
    static void Require(bool value, string error) { if (!value) throw new InvalidDataException(error); }
    public static void ConnectionCheck(SSHConnection c)
    {
        Require(!string.IsNullOrEmpty(c.Alias) && !c.Alias.StartsWith('-') && c.Alias.EnumerateRunes().All(r => Rune.IsLetterOrDigit(r) || Rune.GetUnicodeCategory(r) is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber || r.Value is '.' or '_' or '-'), "Invalid alias.");
        foreach (string value in new[] { c.Hostname, c.User, c.IdentityFile, c.ProxyJump }) Require(value != null && new UTF8Encoding(false, true).GetByteCount(value) <= 4096 && !value.EnumerateRunes().Any(r => Rune.GetUnicodeCategory(r) is UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator || r.Value == '#'), "Invalid connection field.");
        Require(c.Hostname.Length > 0 && c.Port is >= 1 and <= 65535, "Missing hostname or invalid port.");
    }
    public SSHHost[] Hosts => Array(root["hosts"]).Select(n => n!.Deserialize<SSHHost>(Json) ?? throw new InvalidDataException("Missing host.")).ToArray();
    public JsonObject Catalog => (JsonObject)root["catalog"]!.DeepClone();
    public SSHGroupChoice[] GroupChoices
    {
        get
        {
            var groups=Array(root["catalog"]!["groups"]); var map=groups.ToDictionary(g=>Id(g!["id"]));
            string Label(Guid id) { var names=new List<string>(); Guid? current=id; while(current.HasValue && names.Count<8) { var g=map[current.Value]!; names.Insert(0,Text(g["name"])); current=g["parentID"]==null?null:Id(g["parentID"]); } return string.Join(" / ",names); }
            return groups.Select(g=>new SSHGroupChoice(Id(g!["id"]),Text(g["name"]),g["parentID"]==null?null:Id(g["parentID"]),Label(Id(g["id"])))).ToArray();
        }
    }
    public string[] Groups => Array(root["catalog"]!["groups"]).Select(n => Text(n!["name"])).ToArray();
    public void Validate()
    {
        var catalog = root["catalog"] as JsonObject ?? throw new InvalidDataException("Missing catalog.");
        Require(catalog["version"]?.GetValue<int>() == 1, "Unsupported catalog version."); _ = Id(catalog["id"]);
        var groups = Array(catalog["groups"]); var records = Array(catalog["hosts"]); var bindings = Array(catalog["deviceBindings"]);
        Require(groups.Count <= 1000 && records.Count <= 20000 && bindings.Count <= 20000, "Catalog limit exceeded.");
        var groupIds = new HashSet<Guid>();
        foreach (var g in groups) { Require(groupIds.Add(Id(g!["id"])), "Duplicate group."); string name = Text(g["name"]); Require(!string.IsNullOrWhiteSpace(name) && Count(name) <= 100, "Invalid group name."); }
        var ids = new HashSet<Guid>(); var identities = new HashSet<string>(StringComparer.Ordinal);
        foreach (var r in records)
        {
            Require(ids.Add(Id(r!["id"])), "Duplicate record.");
            string alias = Text(r["alias"]); ConnectionCheck(new() { Alias = alias, Hostname = "validation-only" });
            Require(r["groupID"] == null || groupIds.Contains(Id(r["groupID"])), "Missing group.");
            Require(Text(r["origin"]) is "managed" or "external" && identities.Add(Text(r["source"]) + "\n" + alias), "Invalid host record.");
            Require(Count(Text(r["displayName"])) <= 200, "Display name too long.");
            var tags = r["tags"] == null ? new JsonArray() : Array(r["tags"]); Require(tags.Count <= 50 && tags.All(t => Count(Text(t)) <= 100), "Invalid tags.");
            if (r["lastConnected"] != null) Require(double.IsFinite(r["lastConnected"]!.GetValue<double>()), "Invalid Apple date.");
            if (r["credential"] != null) { _ = Id(r["credential"]!["id"]); Require(Text(r["credential"]!["kind"]) is "openSSH" or "agent" or "localKey" or "password", "Invalid credential kind."); }
        }
        foreach (var b in bindings) { _ = Id(b!["id"]); _ = Id(b["credentialID"]); Require(Encoding.UTF8.GetByteCount(Text(b["localIdentityFile"])) <= 4096, "Invalid binding."); }
        var hosts = Hosts; Require(hosts.Length <= 20000, "Too many hosts.");
        foreach (var h in hosts)
        {
            ConnectionCheck(h.Connection); Require(h.Authentication is "automatic" or "agent" or "privateKey" or "password", "Unknown authentication.");
            Require(h.Authentication != "privateKey" || h.RequiresKeyBinding == true || h.Connection.IdentityFile.Length > 0, "Private key needs a device binding.");
            foreach (var s in new[] { h.Password, h.KeyPassphrase }) Require(s == null || Encoding.UTF8.GetByteCount(s) <= 4096 && s.IndexOfAny(['\r', '\n', '\0']) < 0, "Invalid credential.");
        }
        Require(root["migrationArchive"] is JsonObject, "Missing migration archive.");
        foreach (var entry in root["migrationArchive"]!.AsObject()) { try { _ = Convert.FromBase64String(Text(entry.Value)); } catch (FormatException) { throw new InvalidDataException("Invalid migration archive encoding."); } }
        if (root["legacyPreferences"] != null) foreach (var entry in root["legacyPreferences"]!.AsObject()) foreach (var text in Array(entry.Value)) _ = text!.GetValue<string>();
        if (root["sync"] is {} sync && SSHSyncCodec.IsWritable(sync)) SSHSyncCodec.ValidateState(sync.AsObject());
        // Preserve unknown optional local fields. Unsupported backend links remain
        // read-only; the official WebDAV state is validated above.
        ProductPolicy.Validate(new { version = 1, groups = groups.Select(g => new { id = Id(g!["id"]).ToString(), parent = g["parentID"] == null ? null : Id(g["parentID"]).ToString() }), hosts = hosts.Select(h => new { alias = h.Connection.Alias, jumps = System.Array.Empty<string>() }) });
    }
    public void ValidateRouting() => ProductPolicy.Validate(new { version = 1, hosts = Hosts.Select(h => new { alias = h.Connection.Alias, jumps = Jumps(h.Connection.ProxyJump) }) });
    public static string[] Jumps(string text) => string.IsNullOrWhiteSpace(text) || text == "none" ? [] : text.Split(',', StringSplitOptions.TrimEntries);
    void Editable() { if (ReadOnly) throw new InvalidOperationException("This vault is linked to an unsupported sync backend and remains read-only."); }
    public void Upsert(SSHHost host, string displayName = "", string? group = null, string tags = "", bool favorite = false)
    {
        if(!Hosts.Any(h=>h.Connection.Alias==host.Connection.Alias)&&Array(root["catalog"]!["hosts"]).Any(r=>Text(r!["origin"])=="external"&&Text(r["alias"])==host.Connection.Alias))throw new InvalidDataException("Alias belongs to local external organization; choose another vault alias.");
        Editable(); ConnectionCheck(host.Connection);
        var values = Array(root["hosts"]); var existing = values.FirstOrDefault(n => Text(n!["connection"]!["alias"]) == host.Connection.Alias);
        var node = JsonSerializer.SerializeToNode(host, Json)!.AsObject();
        if (existing != null)
        {
            var old = existing.Deserialize<SSHHost>(Json)!;
            // Credentials are scoped to endpoint + user + authentication context.
            if (old.Connection.Hostname != host.Connection.Hostname || old.Connection.Port != host.Connection.Port || old.Connection.User != host.Connection.User || old.Connection.ProxyJump != host.Connection.ProxyJump || old.Authentication != host.Authentication || old.Connection.IdentityFile != host.Connection.IdentityFile)
            { node["password"] = null; node["keyPassphrase"] = null; }
            foreach (var p in existing.AsObject()) if (!node.ContainsKey(p.Key)) node[p.Key] = p.Value?.DeepClone();
            values[values.IndexOf(existing)] = node;
        }
        else values.Add(node);
        var catalog = root["catalog"]!; var records = Array(catalog["hosts"]);
        var record = records.FirstOrDefault(n => Text(n!["alias"]) == host.Connection.Alias && Text(n["origin"]) == "managed")?.AsObject();
        if (record == null) { record = new JsonObject { ["id"] = Guid.NewGuid().ToString(), ["alias"] = host.Connection.Alias, ["source"] = "ion-managed", ["origin"] = "managed" }; records.Add(record); }
        record["displayName"] = displayName; record["tags"] = new JsonArray(tags.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).Distinct(StringComparer.OrdinalIgnoreCase).Select(t => (JsonNode?)JsonValue.Create(t)).ToArray()); record["favorite"] = favorite;
        record["groupID"] = group == null ? null : Array(catalog["groups"]).Single(g => Guid.TryParse(group,out var requested) ? Id(g!["id"])==requested : Text(g!["name"]) == group)!["id"]!.DeepClone(); Validate();
    }
    public void Remove(string alias) { Editable(); var hosts = Array(root["hosts"]); var h = hosts.Single(n => Text(n!["connection"]!["alias"]) == alias); hosts.Remove(h); var records = Array(root["catalog"]!["hosts"]); foreach (var r in records.Where(n => Text(n!["alias"]) == alias && Text(n["origin"])=="managed").ToArray()) records.Remove(r); Validate(); }
    public void AddGroup(string name,string? parentId=null) { Editable(); Array(root["catalog"]!["groups"]).Add(new JsonObject { ["id"] = Guid.NewGuid().ToString(), ["name"] = name, ["parentID"]=parentId }); Validate(); }
    public void UpdateGroup(Guid id,string name,Guid? parent)
    {
        Editable(); var g=Array(root["catalog"]!["groups"]).Single(g=>Id(g!["id"])==id)!; g["name"]=name;g["parentID"]=parent?.ToString();Validate();
    }
    public void RemoveGroup(Guid id)
    {
        Editable();var groups=Array(root["catalog"]!["groups"]);
        Require(!groups.Any(g=>g!["parentID"]!=null && Id(g["parentID"])==id) && !Array(root["catalog"]!["hosts"]).Any(h=>h!["groupID"]!=null && Id(h["groupID"])==id),"Move group children and assigned hosts before deleting this group.");
        groups.Remove(groups.Single(g=>Id(g!["id"])==id));Validate();
    }
    public void Rename(string oldAlias,string newAlias)
    {
        Editable();ConnectionCheck(new() {Alias=newAlias,Hostname="validation-only"}); Require(!Hosts.Any(h=>h.Connection.Alias==newAlias),"Alias already exists.");
        var values=Array(root["hosts"]); values.Single(h=>Text(h!["connection"]!["alias"])==oldAlias)!["connection"]!["alias"]=newAlias;
        foreach(var h in values) { var c=h!["connection"]!; var jumps=Jumps(Text(c["proxyJump"])); if(jumps.Contains(oldAlias,StringComparer.Ordinal)) c["proxyJump"]=string.Join(",",jumps.Select(j=>j==oldAlias?newAlias:j)); }
        foreach(var r in Array(root["catalog"]!["hosts"]).Where(r=>Text(r!["alias"])==oldAlias && Text(r["origin"])=="managed")) r!["alias"]=newAlias; Validate();
    }
    public void MarkConnected(string alias) { if (ReadOnly) return; foreach (var r in Array(root["catalog"]!["hosts"]).Where(n => Text(n!["alias"]) == alias && Text(n["origin"])=="managed")) r!["lastConnected"] = (DateTimeOffset.UtcNow - new DateTimeOffset(2001, 1, 1, 0, 0, 0, TimeSpan.Zero)).TotalSeconds; }
    public void RebindAfterRestore() { Editable(); root["catalog"]!["deviceBindings"] = new JsonArray(); foreach (var h in Array(root["hosts"])) { if (Text(h!["connection"]!["identityFile"]).Length > 0) { h["connection"]!["identityFile"] = ""; h["keyPassphrase"] = null; h["requiresKeyBinding"] = true; } } Validate(); }
}
public sealed record SSHImportPreview(SSHHost[] Hosts, string[] Warnings);
public static class SSHConfigImport
{
    public static SSHImportPreview Preview(string text)
    {
        if (Encoding.UTF8.GetByteCount(text) > 1024 * 1024) throw new InvalidDataException("SSH config exceeds 1 MiB.");
        var result = new List<SSHHost>(); var warnings = new List<string>(); var fields = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase); string? alias = null; bool rejected = false;
        void Flush()
        {
            if (alias == null) return;
            if (!rejected) try { var c = new SSHConnection { Alias = alias, Hostname = fields.GetValueOrDefault("HostName", alias), User = fields.GetValueOrDefault("User", ""), Port = fields.TryGetValue("Port", out var port) && int.TryParse(port, out int p) ? p : fields.ContainsKey("Port") ? 0 : 22, IdentityFile = fields.GetValueOrDefault("IdentityFile", ""), ProxyJump = fields.GetValueOrDefault("ProxyJump", "") }; SSHDocument.ConnectionCheck(c); result.Add(new() { Connection = c, RequiresKeyBinding = c.IdentityFile.Length > 0 }); } catch (InvalidDataException) { warnings.Add("Rejected invalid Host block."); }
            else warnings.Add("Skipped Host block with unsupported directives.");
            fields.Clear(); alias = null; rejected = false;
        }
        int line = 0;
        foreach (string raw in text.Replace("\r\n", "\n").Split('\n'))
        {
            line++; string s = raw.Trim(); if (s.Length == 0 || s.StartsWith('#')) continue;
            int split = s.IndexOfAny([' ', '\t', '=']); string key = split < 0 ? s : s[..split]; string value = split < 0 ? "" : s[(split + 1)..].TrimStart(' ', '\t', '=');
            if (key.Equals("Host", StringComparison.OrdinalIgnoreCase)) { Flush(); alias = value; if (value.IndexOfAny(['*', '?', '!', ' ', '\t', '"', '\'']) >= 0) rejected = true; continue; }
            if (key.Equals("Match", StringComparison.OrdinalIgnoreCase)) { Flush(); rejected = true; warnings.Add($"Line {line}: Match ignored."); continue; }
            if (alias == null) { warnings.Add($"Line {line}: global or external directive ignored."); continue; }
            if (!new[] { "HostName", "User", "Port", "IdentityFile", "ProxyJump" }.Contains(key, StringComparer.OrdinalIgnoreCase) || value.IndexOfAny(['%', '$', '"', '\'', '#', '\0']) >= 0 || !fields.TryAdd(key, value)) { rejected = true; warnings.Add($"Line {line}: unsupported or ambiguous field; block skipped."); }
        }
        Flush(); if (result.Select(h => h.Connection.Alias).Distinct(StringComparer.Ordinal).Count() != result.Count) throw new InvalidDataException("Duplicate aliases in import.");
        return new(result.ToArray(), warnings.ToArray());
    }
}
