using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Runtime.Versioning;
using Ion.Platform.SSHBridge;

namespace Ion.Platform;

public sealed record SSHCatalogEntry(string Id,string Source,string SourcePath,SSHConnection Connection,string Title,string Group,Guid? GroupId,string[] Tags,bool Favorite,double? LastConnected,string Authentication,bool SyncCredentials,bool RequiresKeyBinding,string? Unavailable=null,string? ConfigDigest=null,string? RouteStamp=null,bool HasPassword=false,bool HasPassphrase=false)
{
    public string Alias=>Connection.Alias;
    public bool Managed=>Source=="vault";
    public string Endpoint=>(Connection.User.Length>0?Connection.User+"@":"")+$"{Connection.Hostname}:{Connection.Port}";
}
public sealed record SSHExternalOrganization(Guid Id,string Alias,string SourcePath,string DisplayName,Guid? GroupId,string[] Tags,bool Favorite,double? LastConnected);
public sealed record SSHCatalogSnapshot(long Epoch,string Revision,bool ReadOnly,SSHCatalogEntry[] Entries,SSHGroupChoice[] Groups,SSHExternalOrganization[]? ExternalOrganization=null);
public sealed record SSHExternalCatalog(SSHCatalogEntry[] Entries,string? Notice);

public static class SSHCatalog
{
    internal static string Revision(SSHDocument document)
    {byte[] bytes=document.Encode();try{return Convert.ToHexString(SHA256.HashData(bytes));}finally{CryptographicOperations.ZeroMemory(bytes);}}
    internal static SSHCatalogSnapshot Project(SSHDocument document,long epoch)
    {
        var catalog=document.Catalog["hosts"]!.AsArray();var groups=document.GroupChoices;
        var entries=document.Root["hosts"]!.AsArray().Select(node=>
        {
            var c=node!["connection"]!.Deserialize<SSHConnection>(SSHDocument.Json)!;
            var record=catalog.FirstOrDefault(r=>r?["alias"]?.GetValue<string>()==c.Alias&&r?["origin"]?.GetValue<string>()=="managed");
            Guid? group=Guid.TryParse(record?["groupID"]?.GetValue<string>(),out var id)?id:null;
            string title=record?["displayName"]?.GetValue<string>()??"";
            return new SSHCatalogEntry("vault:"+(record?["id"]?.GetValue<string>()??c.Alias),"vault","ion-managed",c,string.IsNullOrWhiteSpace(title)?c.Alias:title,groups.FirstOrDefault(g=>g.Id==group)?.PathName??"",group,record?["tags"]?.AsArray().Select(t=>t!.GetValue<string>()).ToArray()??[],record?["favorite"]?.GetValue<bool>()==true,record?["lastConnected"]?.GetValue<double>(),node["authentication"]?.GetValue<string>()??"automatic",node["syncCredentials"]?.GetValue<bool>()==true,node["requiresKeyBinding"]?.GetValue<bool>()==true,HasPassword:!string.IsNullOrEmpty(node["password"]?.GetValue<string>()),HasPassphrase:!string.IsNullOrEmpty(node["keyPassphrase"]?.GetValue<string>()));
        }).ToArray();var organization=catalog.Where(r=>r?["origin"]?.GetValue<string>()=="external").Select(r=>new SSHExternalOrganization(Guid.Parse(r!["id"]!.GetValue<string>()),r["alias"]!.GetValue<string>(),r["source"]!.GetValue<string>(),r["displayName"]?.GetValue<string>()??"",Guid.TryParse(r["groupID"]?.GetValue<string>(),out var id)?id:null,r["tags"]?.AsArray().Select(t=>t!.GetValue<string>()).ToArray()??[],r["favorite"]?.GetValue<bool>()==true,r["lastConnected"]?.GetValue<double>())).ToArray();return new(epoch,Revision(document),document.ReadOnly,entries,groups,organization);
    }
    public static SSHCatalogEntry[] OrganizeExternal(SSHCatalogSnapshot? snapshot,IEnumerable<SSHCatalogEntry> entries)=>entries.Select(row=>
    {
        var record=snapshot?.ExternalOrganization?.SingleOrDefault(r=>r.Alias==row.Alias&&r.SourcePath.Equals(row.SourcePath,StringComparison.OrdinalIgnoreCase));
        return record==null?row:row with{Title=string.IsNullOrWhiteSpace(record.DisplayName)?row.Alias:record.DisplayName,GroupId=record.GroupId,Group=snapshot!.Groups.FirstOrDefault(g=>g.Id==record.GroupId)?.PathName??"",Tags=record.Tags,Favorite=record.Favorite,LastConnected=record.LastConnected};
    }).ToArray();
    public static SSHCatalogEntry[] Filter(IEnumerable<SSHCatalogEntry> entries,string query,string category="all",string source="all",Guid? group=null,IEnumerable<SSHGroupChoice>? groups=null)
    {
        var rows=entries.Where(r=>source=="all"||r.Source==source);
        if(group!=null){var ids=new HashSet<Guid>{group.Value};bool added;do{added=false;foreach(var child in groups??[])if(child.ParentId is {} p&&ids.Contains(p))added|=ids.Add(child.Id);}while(added);rows=rows.Where(r=>r.GroupId is {} id&&ids.Contains(id));}
        rows=category switch{"favorites"=>rows.Where(r=>r.Favorite),"recent"=>rows.Where(r=>r.LastConnected!=null),"ungrouped"=>rows.Where(r=>r.GroupId==null),_=>rows};
        string[] terms=query.Split((char[]?)null,StringSplitOptions.RemoveEmptyEntries);rows=rows.Where(r=>terms.All(term=>(r.Title+" "+r.Alias+" "+r.Endpoint+" "+r.Group+" "+string.Join(" ",r.Tags)).Contains(term,StringComparison.OrdinalIgnoreCase)));
        return category=="recent"?rows.OrderByDescending(r=>r.LastConnected).ThenBy(r=>r.Title,StringComparer.CurrentCultureIgnoreCase).ToArray():rows.OrderByDescending(r=>r.Favorite).ThenBy(r=>r.Title,StringComparer.CurrentCultureIgnoreCase).ThenBy(r=>r.Id,StringComparer.Ordinal).ToArray();
    }
    public static string ResolutionStamp(SSHExternalResolution resolved)=>Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(resolved.Route.Select(h=>new{h.Connection,h.Authentication}))));
    public static SSHExternalCatalog ReadExternal(string? home=null,string? systemConfig=null)
    {
        home??=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);string path=Path.GetFullPath(Path.Combine(home,".ssh","config"));
        try
        {
            if(!File.Exists(path))return new([],null);if(new FileInfo(path).Length>1024*1024)return new([],"SSH config exceeds 1 MiB; use the native SSH command.");
            byte[] bytes=File.ReadAllBytes(path);if(bytes.Length>1024*1024)throw new InvalidDataException("Configuration exceeds size limit.");string text=new UTF8Encoding(false,true).GetString(bytes).TrimStart('\ufeff');string digest=Convert.ToHexString(SHA256.HashData(bytes));var aliases=new HashSet<string>(StringComparer.OrdinalIgnoreCase);bool skipped=false;
            foreach(string raw in text.Replace("\r\n","\n").Split('\n'))
            {
                string line=raw.Trim();int split=line.IndexOfAny([' ','\t','=']);if(split<0||!line[..split].Equals("host",StringComparison.OrdinalIgnoreCase))continue;
                foreach(string name in line[(split+1)..].Split([' ','\t'],StringSplitOptions.RemoveEmptyEntries))
                {
                    if(name.StartsWith('#'))break;
                    try{SSHDocument.ConnectionCheck(new(){Alias=name,Hostname="validation-only"});if(aliases.Count>=512){skipped=true;break;}aliases.Add(name);}catch(InvalidDataException){skipped=true;}
                }
            }
            var result=new List<SSHCatalogEntry>();
            foreach(string alias in aliases)
            {
                var resolved=SSHExternalConfig.Resolve([alias],home,systemConfig);var h=resolved.Route.LastOrDefault();string id="openssh:"+Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(path.ToUpperInvariant()+"\0"+alias.ToUpperInvariant())));
                result.Add(new(id,"openssh",path,h?.Connection??new(){Alias=alias,Hostname=alias},alias,"",null,[],false,null,h?.Authentication??"automatic",false,false,resolved.Target==null?resolved.NativeReason:null,digest,ResolutionStamp(resolved)));
            }
            return new(result.ToArray(),skipped?"Only explicit aliases are listed (up to 512); wildcard/complex entries remain available through native SSH.":null);
        }
        catch(Exception ex)when(ex is IOException or UnauthorizedAccessException or ArgumentException or DecoderFallbackException){return new([],"External SSH config could not be safely read; it has not been modified.");}
    }
}

[SupportedOSPlatform("windows")]
public sealed partial class SSHVaultService
{
    public Task<SSHCatalogSnapshot> CatalogAsync(CancellationToken token=default)=>Serial(epoch=>{Unlocked();return SSHCatalog.Project(document!,epoch);},token);
    public Task<SSHDocument> SnapshotForCatalogAsync(SSHCatalogSnapshot expected,CancellationToken token=default)=>Serial(epoch=>
    {
        Unlocked();if(expected.Epoch!=epoch||expected.Revision!=SSHCatalog.Revision(document!))throw new InvalidOperationException("Connection list changed; refresh and select the connection again.");Touch();return document!.Clone();
    },token);
    public Task EditCatalogAsync(SSHCatalogSnapshot expected,Action<SSHDocument> edit,CancellationToken token=default)=>EditAsync(d=>
    {
        if(expected.Epoch!=Interlocked.Read(ref generation))throw new OperationCanceledException("Vault lock invalidated this editor.");
        if(expected.Revision!=SSHCatalog.Revision(d))throw new InvalidOperationException("Connections or groups changed in the background. Cancel and reopen this form; your current input is retained.");
        edit(d);
    },token);
}
