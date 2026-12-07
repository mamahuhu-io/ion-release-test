using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace Ion.Platform;

// Pure decisions live in ion-core. Only UUIDs and SHA-256 fingerprints cross ABI;
// local payload serialization, AEAD, protected persistence and transport stay here.
internal static class SSHSyncRules
{
    [DllImport("ion-product-core.dll",CallingConvention=CallingConvention.Cdecl)]static extern int ion_product_sync_merge(byte[] input,nuint length,byte[] output,nuint capacity,out nuint written);
    [DllImport("ion-product-core.dll",CallingConvention=CallingConvention.Cdecl)]static extern int ion_product_sync_stage(byte[] input,nuint length,byte[] output,nuint capacity,out nuint written);
    internal static string? Fingerprint(byte[]? body)=>body==null?null:Convert.ToHexString(SHA256.HashData(body));
    internal static JsonNode? Entry(JsonNode? entry)
    {
        if(entry==null)return null;return new JsonObject{["revision"]=Guid.Parse(SSHSyncCodec.Text(entry["revision"])).ToString().ToUpperInvariant(),["body"]=entry["body"]==null?null:Fingerprint(Convert.FromBase64String(SSHSyncCodec.Text(entry["body"]))),["previous"]=entry["previous"]==null?null:Fingerprint(Convert.FromBase64String(SSHSyncCodec.Text(entry["previous"])))};
    }
    internal static Dictionary<string,string> Decide(JsonArray rows,bool stage)
    {
        SSHSyncCodec.Need(rows.Count<=50000);byte[] input=SSHSyncCodec.Canonical(new JsonObject{["version"]=1,["entries"]=rows});SSHSyncCodec.Need(input.Length<=64*1024*1024);
        // Output is smaller than the metadata input, including the empty request.
        byte[] output=new byte[Math.Min(8*1024*1024,input.Length+1024)];nuint written;int rc=stage?ion_product_sync_stage(input,(nuint)input.Length,output,(nuint)output.Length,out written):ion_product_sync_merge(input,(nuint)input.Length,output,(nuint)output.Length,out written);
        if(rc!=0 || written>(nuint)output.Length)throw new InvalidDataException("Shared sync rules rejected the metadata; local data retained.");
        var result=SSHSyncCodec.Parse(output.AsSpan(0,(int)written).ToArray());SSHSyncCodec.Keys(result,"version","decisions");SSHSyncCodec.Need(result["version"]!.GetValue<int>()==1 && result["decisions"]!.AsArray().Count==rows.Count);
        return result["decisions"]!.AsArray().ToDictionary(d=>SSHSyncCodec.Text(d!["id"]),d=>SSHSyncCodec.Text(d!["side"]),StringComparer.Ordinal);
    }
}
