using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    bool CanManage=>browserState.Selected is [var entry]&&entry.Permissions is {} permissions&&(permissions&0xf000) is 0x4000 or 0x8000;
    async Task ManageEntry(string action)
    {
        if(closed||pickingFiles||Listing||resolved==null||!session.Running)return;
        var selected=browserState.Selected;if(action!="create"&&(!CanManage||selected.Length!=1))return;
        string directory=resolved;long revision=fileSelectionRevision;SFTPEntry? entry=action=="create"?null:selected.Single();
        var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=session.FileEndpointLabel+"\n"+SFTPEntry.DisplayText(directory),TextWrapping=TextWrapping.Wrap});
        var name=new TextBox{Header=L("名称","Name"),Text=action=="rename"?entry!.Name:"",MaxLength=255};
        if(action!="delete")body.Children.Add(name);else body.Children.Add(new TextBlock{Text=L("永久删除：","Permanently delete: ")+SFTPEntry.DisplayText(entry!.Name)+"\n"+(entry.IsDirectory?L("仅删除空目录，不递归删除内容。","Only empty directories can be removed; contents are never deleted recursively."):L("远端服务器不提供回收站，此操作不能撤销。","The remote server has no recycle bin; this operation cannot be undone.")),TextWrapping=TextWrapping.Wrap});
        var error=new TextBlock{TextWrapping=TextWrapping.Wrap};body.Children.Add(error);var form=SFTPWorkflowUI.Dialog(dialog.XamlRoot,dialog.RequestedTheme,action=="create"?L("新建目录","New directory"):action=="rename"?L("重命名","Rename"):L("删除所选项","Delete selected item"),body,action=="delete"?L("删除","Delete"):L("保存","Save"));
        pickingFiles=true;modalState?.Invoke(true);fileSelectionCancellation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);var token=fileSelectionCancellation.Token;bool applied=false,saving=false;Task savingWork=Task.CompletedTask;
        form.PrimaryButtonClick+=async(_,e)=>
        {
            e.Cancel=true;if(saving)return;var defer=e.GetDeferral();saving=true;form.IsPrimaryButtonEnabled=false;
            try{if(!SelectionContextValid(revision,directory))throw new OperationCanceledException();string value=name.Text;
                savingWork=action=="create"?session.MakeDirectoryAsync(directory,value,token):action=="rename"?session.RenameEntryAsync(directory,entry!,value,token):session.DeleteEntryAsync(directory,entry!,token);await savingWork;
                applied=true;
            }catch(Exception ex){error.Text=ex.Message;}finally{saving=false;form.IsPrimaryButtonEnabled=true;defer.Complete();if(applied)form.Hide();}
        };
        form.Closing+=(_,e)=>{if(saving){e.Cancel=true;fileSelectionCancellation.Cancel();error.Text=L("等待已发出的操作收尾；关闭后请刷新核对。","Waiting for the issued operation; refresh to verify its outcome.");}};
        try{fileSelectionDialog=form;await SFTPWorkflowUI.Show(form,token,ManagementDialogObserver);}catch(OperationCanceledException){}finally{try{await savingWork;}catch{}fileSelectionDialog=null;fileSelectionCancellation.Dispose();fileSelectionCancellation=null;pickingFiles=false;modalState?.Invoke(false);}
        if(applied&&!closed&&panelVisible&&resolved==directory)Begin(directory,manual:false);
    }
    internal Action<ContentDialog?>? ManagementDialogObserver;
    void InitializeDropUploads()
    {
        entries.AllowDrop=true;
        entries.DragOver+=(_,e)=>{bool accepted=!closed&&!pickingFiles&&!Listing&&resolved!=null&&session.Running&&e.DataView.Contains(StandardDataFormats.StorageItems);e.AcceptedOperation=accepted?DataPackageOperation.Copy:DataPackageOperation.None;if(accepted){e.DragUIOverride.Caption=L("上传到当前远端目录","Upload to current remote directory");e.DragUIOverride.IsCaptionVisible=true;}};
        entries.Drop+=async(_,e)=>
        {
            if(closed||pickingFiles||Listing||resolved==null||!session.Running||!e.DataView.Contains(StandardDataFormats.StorageItems))return;
            string directory=resolved;long revision=fileSelectionRevision;var defer=e.GetDeferral();
            pickingFiles=true;modalState?.Invoke(true);fileSelectionCancellation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);var token=fileSelectionCancellation.Token;
            try
            {
                var items=await e.DataView.GetStorageItemsAsync();await ConfirmDroppedPaths(items.Select(i=>i.Path).ToArray(),directory,revision,token);
            }catch(Exception ex){status.Text=ex is OperationCanceledException?L("未上传：目录或会话已变化。","Nothing uploaded: directory or session changed."):ex.Message;}
            finally{fileSelectionDialog=null;fileSelectionCancellation.Dispose();fileSelectionCancellation=null;pickingFiles=false;modalState?.Invoke(false);defer.Complete();}

        };
    }
    internal async Task ConfirmDroppedPaths(string[] paths,string directory,long revision,CancellationToken token)
    {
        token.ThrowIfCancellationRequested();if(!SelectionContextValid(revision,directory))throw new OperationCanceledException();var pairs=SFTPWorkflowSelection.Upload(directory,paths);
        var body=new TextBlock{Text=session.FileEndpointLabel+"\n"+L("上传到：","Upload to: ")+SFTPEntry.DisplayText(directory)+"\n"+string.Join("\n",pairs.Take(64).Select(p=>SFTPEntry.DisplayText(p.LocalPath))),TextWrapping=TextWrapping.Wrap};
        var form=SFTPWorkflowUI.Dialog(dialog.XamlRoot,dialog.RequestedTheme,L("确认拖拽上传","Confirm dropped upload"),body,L("加入传输","Add to transfers"));fileSelectionDialog=form;
        if(await SFTPWorkflowUI.Show(form,token,ManagementDialogObserver)==ContentDialogResult.Primary&&SelectionContextValid(revision,directory))_ = ObservePickedBatch(queue.EnqueueSelectionsAsync(true,pairs,L("拖拽上传","Dropped upload")));
    }

}
