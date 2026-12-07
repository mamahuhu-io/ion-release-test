using Ion.Platform;
using Ion.Platform.SSHBridge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Security.Cryptography;
using static Ion.Platform.UILanguage;
namespace Ion.App;

public partial class App
{
    async Task OpenExternalCatalog(SSHCatalogEntry target,WorkspaceView? append=null)
    {
        SSHSession? session=null;TerminalView? origin=append?.Active??CurrentWorkspace?.Active;
        try
        {
            if(target.Managed||target.Source!="openssh"||target.Unavailable!=null)throw new InvalidOperationException(L("此来源不能作为外部受管连接打开。","This source cannot open as an external managed connection."));
            if(append==null&&tabs.TabItems.Count>=12||append!=null&&append.Count>=4)throw new InvalidOperationException(L("最多12个页签。","At most 12 tabs."));
            string config=Path.GetFullPath(target.SourcePath);string home=Directory.GetParent(Path.GetDirectoryName(config)!)!.FullName;
            if(!config.Equals(Path.Combine(home,".ssh","config"),StringComparison.OrdinalIgnoreCase))throw new InvalidDataException("Unexpected external config source.");
            string Digest(){if(new FileInfo(config).Length>1024*1024)throw new InvalidDataException("External config too large.");return Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(config)));}
            if(Digest()!=target.ConfigDigest)throw new InvalidOperationException(L("外部配置已变化，请刷新连接列表后重选。","External config changed. Refresh the connection list and select again."));
            var resolved=SSHExternalConfig.Resolve([target.Alias],home,sshCatalogSystemOverride);
            if(resolved.Target==null||SSHCatalog.ResolutionStamp(resolved)!=target.RouteStamp||Digest()!=target.ConfigDigest)throw new InvalidOperationException(L("外部连接解析已变化，请刷新列表；不会改连同名保险库主机。","External resolution changed. Refresh the list; no same-name vault fallback is used."));
            sshTrust??=new(paths);session=new(resolved.Route,(key,ct)=>sshTrust.VerifyAsync(key,ConfirmHostKey,ct),SSHCredentials);
            origin=AttachExternal(resolved.Route[^1],session,target,null,append);await session.Ready;
        }
        catch(Exception ex){if(session!=null&&!session.Ready.IsCompletedSuccessfully)session.Dispose();origin?.ReportConnectionError(ex,target.Alias);}
    }
    async Task OpenExternalRequest(SSHBridgeTarget request,WorkspaceView? append=null)
    {
        SSHSession? session=null;TerminalView? origin=append?.Active??CurrentWorkspace?.Active;
        try
        {
            if(request.Source!="openssh"||request.Arguments==null)throw new InvalidDataException("Expected external source.");
            if(append==null&&tabs.TabItems.Count>=12||append!=null&&append.Count>=4)throw new InvalidOperationException(L("已达到页签或窗格上限。","Tab or pane limit reached."));
            var resolved=SSHExternalConfig.Resolve(request.Arguments);if(resolved.Target==null)throw new InvalidOperationException(L("原外部配置当前不支持受管连接，请使用原生 SSH；不会回退保险库。","The external configuration no longer supports managed SSH; use native SSH. No vault fallback is used."));
            sshTrust??=new(paths);session=new(resolved.Route,(key,ct)=>sshTrust.VerifyAsync(key,ConfirmHostKey,ct),SSHCredentials);origin=AttachExternal(resolved.Route[^1],session,null,request with{Arguments=request.Arguments.ToArray()},append);await session.Ready;
        }
        catch(Exception ex){if(session!=null&&!session.Ready.IsCompletedSuccessfully)session.Dispose();origin?.ReportConnectionError(ex,request.Alias);}
    }
    TerminalView AttachExternal(SSHHost host,SSHSession session,SSHCatalogEntry? catalog,SSHBridgeTarget? request,WorkspaceView? append)
    {
        var workspace=append;
        if(workspace==null)
        {
            workspace=new WorkspaceView(host,session,settings,paths,ConnectBridgeSSH){CommandRequested=DispatchCommand};workspace.Changed+=WorkspaceChanged;workspace.TitleChanged+=QueueTitleRefresh;
            var tab=new TabViewItem{Header=workspace.Title,Tag=workspace,HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch,IsClosable=true};ConfigureTabMenu(tab);tabs.TabItems.Add(tab);tabs.SelectedItem=tab;
        }
        else workspace.AddRemote(host,session);
        workspace.Active.CatalogSource=catalog;workspace.Active.SourceRequest=request;FocusSelected();return workspace.Active;
    }
    void ReconnectActiveSSH()
    {
        if(CurrentWorkspace?.Active is not{IsRemote:true,Running:false,SSHHostAlias:string alias} pane)return;
        if(pane.CatalogSource is{Managed:false} catalog)_ = OpenExternalCatalog(catalog);
        else if(pane.SourceRequest is{Source:"openssh"} request)_ = OpenExternalRequest(request);
        else _ = OpenSSH(alias);
    }

}
