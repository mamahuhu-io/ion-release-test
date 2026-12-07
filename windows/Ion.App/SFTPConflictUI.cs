using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;

static class SFTPConflictUI
{
    internal static async Task<SFTPConflictAnswer?> Review(XamlRoot root,ElementTheme theme,string label,SFTPConflict conflict,CancellationToken token,Action<ContentDialog?>? observe=null)
    {
        var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=label+"\n"+L("本机：","Local: ")+SFTPEntry.DisplayText(conflict.LocalPath)+"\n"+L("远端：","Remote: ")+SFTPEntry.DisplayText(conflict.RemotePath)+global::Ion.Platform.UILanguage.F($"\n目标已有 {conflict.Destination.Size:N0} 字节。",$"\nExisting destination: {conflict.Destination.Size:N0} bytes."),TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true});
        var policy=new ComboBox{ItemsSource=new[]{L("跳过","Skip"),L("保留两份","Keep both"),L("替换已有文件","Replace existing file")},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};body.Children.Add(policy);
        var batch=new CheckBox{Content=L("应用于此批次后续冲突","Apply to later conflicts in this batch")};body.Children.Add(batch);
        body.Children.Add(new TextBlock{Text=L("稍后处理会保留等待状态。替换先验证并写临时文件，再原子提交；服务器不支持时失败并保留原文件。失败替换需重新提交并确认，不直接恢复覆盖。","Later leaves this decision pending. Replacement validates and verifies a temporary file before atomic commit; unsupported servers fail with the original retained. Failed replacements require a new submission and decision."),TextWrapping=TextWrapping.Wrap});
        var form=SFTPWorkflowUI.Dialog(root,theme,L("目标文件已存在","Destination file exists"),body,L("应用选择","Apply choice"));form.CloseButtonText=L("稍后","Later");
        if(await SFTPWorkflowUI.Show(form,token,observe)!=ContentDialogResult.Primary)return null;
        return new(policy.SelectedIndex switch{0=>SFTPConflictChoice.Skip,1=>SFTPConflictChoice.KeepBoth,_=>SFTPConflictChoice.Replace},batch.IsChecked==true);
    }
}
public partial class App
{
    readonly HashSet<Guid> deferredSFTPConflicts=[];
    bool presentingSFTPConflict;
    internal async Task<bool> PresentSFTPConflict(SSHSession? target=null,Action<ContentDialog?>? observe=null)
    {
        if(presentingSFTPConflict||dialogOpen||closing||root.XamlRoot==null)return false;target??=CurrentWorkspace?.Active.RemoteSSH;if(target==null)return false;
        var connection=transferRegistry.ConnectionId(target);if(connection==null)return false;
        var pending=transferRegistry.Conflicts(connection);deferredSFTPConflicts.IntersectWith(transferRegistry.Conflicts().Select(p=>p.Conflict.Id));
        var next=pending.FirstOrDefault(p=>!deferredSFTPConflicts.Contains(p.Conflict.Id));if(next.Conflict==null)return false;presentingSFTPConflict=true;dialogOpen=true;
        try{var answer=await SFTPConflictUI.Review(root.XamlRoot,root.RequestedTheme,next.Label,next.Conflict,CancellationToken.None,observe);deferredSFTPConflicts.Add(next.Conflict.Id);if(answer!=null)transferRegistry.ResolveConflict(next.ConnectionId,next.Conflict.Id,answer);}
        catch(Exception ex){deferredSFTPConflicts.Add(next.Conflict.Id);paths.Log("sftp-conflict-presentation",new{error=ex.GetType().Name});}
        finally{presentingSFTPConflict=false;dialogOpen=false;FocusSelected();}return true;
    }
}
