using Ion.Platform;
namespace Ion.App;

public partial class App
{
    string? sshCatalogHomeOverride,sshCatalogSystemOverride;
    SSHExternalCatalog externalQuick=new([],null);
    string externalQuickStamp="";
    DateTime externalQuickAt;
    async Task<SSHExternalCatalog> QuickExternal()
    {
        string path=Path.Combine(sshCatalogHomeOverride??Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),".ssh","config");string stamp;
        try{var file=new FileInfo(path);stamp=file.Exists?file.Length+":"+file.LastWriteTimeUtc.Ticks:"missing";}catch{stamp="unreadable";}
        if(stamp!=externalQuickStamp||DateTime.UtcNow-externalQuickAt>TimeSpan.FromSeconds(15))
        {externalQuick=await Task.Run(()=>SSHCatalog.ReadExternal(sshCatalogHomeOverride,sshCatalogSystemOverride));externalQuickStamp=stamp;externalQuickAt=DateTime.UtcNow;}
        return externalQuick;
    }
    SSHConnectionSummary Summary(SSHCatalogEntry row)=>new(row.Alias,row.Title,row.Endpoint+" · "+(row.Managed?T("保险库","Vault"):T("外部配置 · 只读","External config · Read-only"))+(row.Unavailable!=null?T(" · 原生 SSH"," · Native SSH"):""),row.Favorite,row.Group,row);
    static bool SameSummary(SSHConnectionSummary a,SSHConnectionSummary b)=>(a with{Entry=null})==(b with{Entry=null})&&(a.Entry==null?b.Entry==null:b.Entry!=null&&(a.Entry with{Tags=Array.Empty<string>()})==(b.Entry with{Tags=Array.Empty<string>()})&&a.Entry.Tags.SequenceEqual(b.Entry.Tags));
    async Task OpenQuickConnection(SSHConnectionSummary row)
    {
        if(dialogOpen||closing)return;
        try
        {
            if(row.Entry is{Managed:false} external){if(external.Unavailable!=null)throw new InvalidOperationException(T("此配置需要原生 SSH，请在连接管理中复制命令。","This configuration needs native SSH; copy its command from connection management."));await OpenExternalCatalog(external);return;}
            if(row.Entry is{} original)
            {
                if(vault?.IsUnlocked!=true)throw new InvalidOperationException(T("请先解锁保险库。","Unlock the vault first."));var current=await vault.CatalogAsync();
                if(!current.Entries.Any(r=>r.Id==original.Id&&r.Connection==original.Connection&&r.Authentication==original.Authentication))throw new InvalidOperationException(T("连接配置已变化，请刷新后重新选择。","Connection changed; refresh and select it again."));await OpenSSH(row.Alias,expectedCatalog:current);
            }
            else await OpenSSH(row.Alias);
        }
        catch(Exception ex){ShowError(ex.Message);}
    }
}
