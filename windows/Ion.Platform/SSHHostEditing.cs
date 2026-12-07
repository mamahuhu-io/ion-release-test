using System.Text.Json.Nodes;
namespace Ion.Platform;

public sealed record SSHHostDraft(SSHConnection Connection,string Authentication,string DisplayName,string Tags,Guid? GroupId,bool Favorite,bool SyncCredentials,bool ClearPassword=false,bool ClearPassphrase=false)
{
    public static SSHHostDraft New(Guid? group=null)=>new(new(){Port=22},"automatic","","",group,false,false);
    public static SSHHostDraft From(SSHCatalogEntry row)=>new(row.Connection,row.Authentication,row.Title==row.Alias?"":row.Title,string.Join(",",row.Tags),row.GroupId,row.Favorite,row.SyncCredentials);
}
public static class SSHHostEditing
{
    static SSHHost Bound(SSHDocument document,SSHCatalogEntry row)
    {
        if(!row.Managed)throw new InvalidOperationException("External configuration is read-only; no vault fallback is permitted.");
        if(!SSHCatalog.Project(document,0).Entries.Any(r=>r.Id==row.Id&&r.Alias==row.Alias))throw new InvalidOperationException("The initiating host no longer exists.");
        return document.Hosts.Single(h=>h.Connection.Alias==row.Alias);
    }
    public static void Save(SSHDocument document,SSHCatalogEntry? original,SSHHostDraft draft,string password="",string passphrase="")
    {
        SSHHost? old=original==null?null:Bound(document,original);
        if(original!=null&&draft.Connection.Alias!=original.Alias)throw new InvalidOperationException("Use Rename alias to update jump references explicitly.");
        if(original==null&&document.Hosts.Any(h=>h.Connection.Alias==draft.Connection.Alias))throw new InvalidOperationException("Alias already exists; original host retained.");
        bool changed=old!=null&&(old.Connection!=draft.Connection||old.Authentication!=draft.Authentication);
        var host=new SSHHost{Connection=draft.Connection,Authentication=draft.Authentication,SyncCredentials=draft.SyncCredentials,Password=draft.ClearPassword?null:password.Length>0?password:changed?null:old?.Password,KeyPassphrase=draft.ClearPassphrase?null:passphrase.Length>0?passphrase:changed?null:old?.KeyPassphrase,RequiresKeyBinding=draft.Authentication=="privateKey"&&(!Path.IsPathFullyQualified(draft.Connection.IdentityFile)||!File.Exists(draft.Connection.IdentityFile))};
        document.Upsert(host,draft.DisplayName,draft.GroupId?.ToString(),draft.Tags,draft.Favorite);
        // Upsert deliberately drops credentials on context change. Only newly typed values may be re-applied atomically to the now-current context.
        if(changed&&(password.Length>0||passphrase.Length>0))document.Upsert(host,draft.DisplayName,draft.GroupId?.ToString(),draft.Tags,draft.Favorite);
        document.ValidateRouting();
    }
    public static void OrganizeExternal(SSHDocument document,SSHCatalogEntry row,string display,string tags,Guid? group,bool favorite,bool connected=false)
    {
        if(document.ReadOnly||row.Managed||row.Source!="openssh"||!Path.IsPathFullyQualified(row.SourcePath))throw new InvalidOperationException("Select a writable external organization record.");
        if(document.Hosts.Any(h=>h.Connection.Alias==row.Alias))throw new InvalidOperationException("This alias also exists in the vault. Rename the vault alias before organizing this external host; the external connection remains available.");
        SSHDocument.ConnectionCheck(row.Connection);var records=document.Root["catalog"]!["hosts"]!.AsArray();
        var record=records.SingleOrDefault(r=>r?["origin"]?.GetValue<string>()=="external"&&r?["alias"]?.GetValue<string>()==row.Alias&&string.Equals(r?["source"]?.GetValue<string>(),row.SourcePath,StringComparison.OrdinalIgnoreCase))?.AsObject();
        if(record==null){record=new JsonObject{["id"]=Guid.NewGuid().ToString(),["alias"]=row.Alias,["origin"]="external",["source"]=row.SourcePath};records.Add(record);}
        record["displayName"]=display.Trim();record["tags"]=new JsonArray(tags.Split(',',StringSplitOptions.RemoveEmptyEntries|StringSplitOptions.TrimEntries).Distinct(StringComparer.Ordinal).Select(t=>(JsonNode?)JsonValue.Create(t)).ToArray());record["groupID"]=group?.ToString();record["favorite"]=favorite;
        if(connected)record["lastConnected"]=(DateTimeOffset.UtcNow-new DateTimeOffset(2001,1,1,0,0,0,TimeSpan.Zero)).TotalSeconds;document.Validate();
    }
    public static void Favorite(SSHDocument document,SSHCatalogEntry row,bool value)
    {if(!row.Managed){OrganizeExternal(document,row,row.Title==row.Alias?"":row.Title,string.Join(",",row.Tags),row.GroupId,value);return;}_=Bound(document,row);var record=document.Root["catalog"]!["hosts"]!.AsArray().SingleOrDefault(r=>r?["origin"]?.GetValue<string>()=="managed"&&r?["alias"]?.GetValue<string>()==row.Alias);if(record==null)throw new InvalidOperationException("Edit this legacy host first to create organization metadata.");record["favorite"]=value;document.Validate();}
    public static void Move(SSHDocument document,IEnumerable<SSHCatalogEntry> targets,Guid? group)
    {
        var rows=targets.ToArray();if(rows.Length==0)throw new InvalidOperationException("Select hosts.");
        foreach(var row in rows){if(!row.Managed){OrganizeExternal(document,row,row.Title==row.Alias?"":row.Title,string.Join(",",row.Tags),group,row.Favorite);continue;}var host=Bound(document,row);var draft=SSHHostDraft.From(row) with{GroupId=group};document.Upsert(host,draft.DisplayName,group?.ToString(),draft.Tags,draft.Favorite);}document.Validate();
    }
    public static void Rename(SSHDocument document,SSHCatalogEntry row,string alias){_=Bound(document,row);document.Rename(row.Alias,alias);document.ValidateRouting();}
    public static void Delete(SSHDocument document,SSHCatalogEntry row)
    {
        _=Bound(document,row);if(document.Hosts.Any(h=>h.Connection.Alias!=row.Alias&&SSHDocument.Jumps(h.Connection.ProxyJump).Contains(row.Alias,StringComparer.Ordinal)))throw new InvalidOperationException("Other hosts use this host as a jump. Update those references before deletion.");document.Remove(row.Alias);document.ValidateRouting();
    }
    public static void DeleteGroup(SSHDocument document,Guid id)
    {
        if(document.ReadOnly)throw new InvalidOperationException("The vault is read-only.");
        var group=document.GroupChoices.Single(g=>g.Id==id);string? destination=group.ParentId?.ToString();
        foreach(var record in document.Root["catalog"]!["hosts"]!.AsArray())if(Guid.TryParse(record?["groupID"]?.GetValue<string>(),out var assigned)&&assigned==id)record!["groupID"]=destination;
        foreach(var child in document.Root["catalog"]!["groups"]!.AsArray())if(Guid.TryParse(child?["parentID"]?.GetValue<string>(),out var parent)&&parent==id)child!["parentID"]=destination;
        document.RemoveGroup(id);
    }
    public static SSHGroupChoice[] AllowedParents(IEnumerable<SSHGroupChoice> groups,Guid? editing)
    {
        var all=groups.ToArray();var excluded=new HashSet<Guid>();if(editing is {} id)excluded.Add(id);bool added;do{added=false;foreach(var g in all)if(g.ParentId is {} p&&excluded.Contains(p))added|=excluded.Add(g.Id);}while(added);return all.Where(g=>!excluded.Contains(g.Id)).ToArray();
    }
}
