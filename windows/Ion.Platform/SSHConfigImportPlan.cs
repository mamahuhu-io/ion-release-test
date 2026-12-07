using System.Security.Cryptography;
using System.Text;
namespace Ion.Platform;

public sealed record SSHConfigImportPlan(string Path,string Digest,SSHImportPreview Preview)
{
    public static async Task<SSHConfigImportPlan> ReadAsync(string path,CancellationToken token=default)
    {
        path=System.IO.Path.GetFullPath(path);if(new FileInfo(path).Length>1024*1024)throw new InvalidDataException("SSH config exceeds 1 MiB.");byte[] bytes=await File.ReadAllBytesAsync(path,token).ConfigureAwait(false);
        try
        {
            if(bytes.Length>1024*1024)throw new InvalidDataException("SSH config exceeds 1 MiB.");
            string text=bytes.AsSpan().StartsWith(new byte[]{0xff,0xfe})?new UnicodeEncoding(false,true,true).GetString(bytes,2,bytes.Length-2):bytes.AsSpan().StartsWith(new byte[]{0xfe,0xff})?new UnicodeEncoding(true,true,true).GetString(bytes,2,bytes.Length-2):new UTF8Encoding(false,true).GetString(bytes).TrimStart('\ufeff');
            var preview=SSHConfigImport.Preview(text);if(preview.Hosts.Length>512)throw new InvalidDataException("Import up to 512 hosts at a time; split this configuration first.");
            return new(path,Convert.ToHexString(SHA256.HashData(bytes)),preview);
        }
        finally{CryptographicOperations.ZeroMemory(bytes);}
    }
    public async Task VerifyAsync(CancellationToken token=default)
    {var current=await ReadAsync(Path,token).ConfigureAwait(false);if(current.Digest!=Digest)throw new IOException("Source config changed after preview. Choose the file again and review the new preview.");}
    public void Apply(SSHDocument document,IEnumerable<string> aliases,Guid? group,CancellationToken token=default)
    {
        var requested=aliases.ToArray();if(requested.Length==0||requested.Distinct(StringComparer.Ordinal).Count()!=requested.Length)throw new InvalidDataException("Choose distinct new hosts to import.");
        var hosts=requested.Select(alias=>Preview.Hosts.SingleOrDefault(h=>h.Connection.Alias==alias)??throw new InvalidDataException("Host is not part of this preview.")).ToArray();
        if(hosts.Any(h=>document.Hosts.Any(existing=>existing.Connection.Alias==h.Connection.Alias)))throw new InvalidDataException("An imported alias already exists. Existing hosts and credentials are retained; deselect conflicts.");
        foreach(var host in hosts){token.ThrowIfCancellationRequested();document.Upsert(host,group:group?.ToString());}document.ValidateRouting();
    }
}
