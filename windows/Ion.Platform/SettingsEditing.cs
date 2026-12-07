using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
namespace Ion.Platform;
public sealed partial class SettingsStore
{
    bool recoveredInvalid;
    JsonObject? observedEditable;
    static readonly HashSet<string> liveFields=new(StringComparer.OrdinalIgnoreCase){"Language","Version","Workspaces","ActiveTab","SftpPanelWidth"};
    static JsonNode MergeKnown(JsonNode? existing,JsonNode known)
    {
        if(existing is JsonObject oldObject&&known is JsonObject newObject)
        {
            var result=(JsonObject)oldObject.DeepClone();foreach(var pair in newObject)result[pair.Key]=pair.Value==null?null:MergeKnown(result[pair.Key],pair.Value);return result;
        }
        // Profile identity, rather than array position, owns any unknown metadata.
        if(existing is JsonArray oldArray&&known is JsonArray newArray&&newArray.All(n=>n is JsonObject o&&o.ContainsKey("Id")))
        {
            var result=new JsonArray();foreach(var node in newArray){string? id=node?["Id"]?.GetValue<string>();var old=oldArray.FirstOrDefault(n=>n is JsonObject o&&o["Id"]?.GetValue<string>()==id);result.Add(node==null?null:MergeKnown(old,node));}return result;
        }
        return known.DeepClone();
    }
    JsonObject Document(AppSettings value)
    {
        JsonObject? existing=null;
        if(File.Exists(paths.Settings))
        {
            try{existing=ReadLanguageDocument(value);}
            catch(Exception ex)when(recoveredInvalid&&ex is JsonException or InvalidDataException){/* Load already preserved invalid bytes before recovery. */}
        }
        return (JsonObject)MergeKnown(existing,JsonSerializer.SerializeToNode(Normalize(value),Json)!);
    }
    static JsonObject EditableProjection(JsonObject document)
    {
        var persisted=ReadPersistedSettings(document);
        var doc=(JsonObject)MergeKnown(document,JsonSerializer.SerializeToNode(Normalize(persisted),Json)!);
        foreach(var key in doc.Select(p=>p.Key).Where(liveFields.Contains).ToArray())doc.Remove(key);
        return doc;
    }
    JsonObject Projection(AppSettings baseline)
    {
        if(!File.Exists(paths.Settings))return EditableProjection((JsonObject)JsonSerializer.SerializeToNode(Normalize(baseline),Json)!);
        try{return EditableProjection(ReadLanguageDocument(baseline));}
        catch(Exception ex)when(recoveredInvalid&&ex is JsonException or InvalidDataException)
        {
            var doc=EditableProjection((JsonObject)JsonSerializer.SerializeToNode(Normalize(baseline),Json)!);
            doc["__ionInvalidReview"]=Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(paths.Settings)));return doc;
        }
    }
    void CheckOrdinarySave(AppSettings value)
    {
        if(observedEditable!=null&&!recoveredInvalid&&!JsonNode.DeepEquals(observedEditable,Projection(value)))throw new SettingsChangedException();
    }
    public (AppSettings Value,SettingsEditReview Review) ReadForReload(AppSettings baseline)
    {
        lock(settingsGate)
        {
            var doc=ReadLanguageDocument(baseline);return (Normalize(ReadPersistedSettings(doc)),new(this,EditableProjection(doc)));
        }
    }
    public void AcceptReload(AppSettings baseline,SettingsEditReview review)
    {
        lock(settingsGate)
        {
            if(!ReferenceEquals(review.Owner,this)||!JsonNode.DeepEquals(review.Projection,Projection(baseline)))throw new SettingsChangedException();
            observedEditable=(JsonObject)review.Projection.DeepClone();writable=true;recoveredInvalid=false;
        }
    }
    public SettingsEditReview ReviewEdit(AppSettings baseline){lock(settingsGate){if(!writable)throw new InvalidOperationException("Read-only settings.");CheckOrdinarySave(baseline);return new(this,Projection(baseline));}}
    public void SaveReviewed(AppSettings value,SettingsEditReview review)
    {
        lock(settingsGate)
        {
            if(!ReferenceEquals(review.Owner,this)||!writable)throw new InvalidOperationException("Invalid settings review.");
            if(!JsonNode.DeepEquals(review.Projection,Projection(value)))throw new SettingsChangedException();
            value.Validate(false);
            var document=Document(value);
            if(File.Exists(paths.Settings)&&!recoveredInvalid)document["Language"]=JsonValue.Create(UILanguage.Normalize(ReadPersistedSettings(ReadLanguageDocument(value)).Language));
            WriteAtomic(Encoding.UTF8.GetBytes(document.ToJsonString(Json)));observedEditable=EditableProjection(document);recoveredInvalid=false;
        }
    }
}
