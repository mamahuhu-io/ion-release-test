using Ion.Platform;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    enum Workflow { Upload,Download,SyncUpload,SyncDownload,Recover }
    async Task RunWorkflow(Workflow kind)
    {
        if(pickingFiles||closed||resolved==null||ownerWindow==0||Listing)return;
        pickingFiles=true;modalState?.Invoke(true);fileSelectionCancellation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);var token=fileSelectionCancellation.Token;
        string directory=resolved;long revision=fileSelectionRevision;var selected=browserState.Selected;
        bool Current()=>SelectionContextValid(revision,directory);
        try
        {
            if(!Current())return;
            if((kind is Workflow.SyncUpload or Workflow.SyncDownload)&&directory=="/")throw new InvalidOperationException(L("请进入远端子目录后同步；远端根目录可使用递归上传、下载。","Enter a remote subdirectory before synchronization; use recursive upload/download at the remote root."));
            if(kind==Workflow.Recover){await SFTPWorkflowUI.Recover(dialog.XamlRoot,dialog.RequestedTheme,session,queue,journalDirectory,token,text=>{if(!closed)status.Text=text;},d=>fileSelectionDialog=d);return;}
            System.Collections.Immutable.ImmutableArray<SFTPBatchSelection> pairs;bool upload=kind is Workflow.Upload or Workflow.SyncUpload,sync=kind is Workflow.SyncUpload or Workflow.SyncDownload;
            if(kind==Workflow.Upload)
            {
                var chosen=await SFTPWorkflowUI.PickMixed(dialog.XamlRoot,dialog.RequestedTheme,ownerWindow,directory,token,d=>fileSelectionDialog=d);if(chosen==null)return;pairs=chosen.Value;
            }
            else
            {
                if(!sync&&selected.Length==0)throw new InvalidOperationException(L("请选择文件或文件夹。","Select files or folders."));
                if(!sync&&selected is [var single]&&!single.IsDirectory&&!single.IsSymbolicLink)
                {
                    var file=SFTPSavePicker.Choose(ownerWindow,single.Name);if(file==null)return;pairs=[new(file,SFTPPath.Join(directory,single.Name))];
                }
                else
                {
                var picker=new Windows.Storage.Pickers.FolderPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,ownerWindow);picker.FileTypeFilter.Add("*");var folder=await picker.PickSingleFolderAsync();if(folder==null)return;
                token.ThrowIfCancellationRequested();if(!Current())return;
                pairs=sync?[new(folder.Path,directory)]:SFTPWorkflowSelection.Download(directory,selected,folder.Path);
                }
            }
            token.ThrowIfCancellationRequested();if(!Current())return;
            if(!sync)
            {
                var work=queue.EnqueueSelectionsAsync(upload,pairs,upload?L("上传","Upload"):L("下载","Download"));status.Text=L("已加入传输队列；冲突在传输任务中确认。","Added to the transfer queue; resolve conflicts in Transfers.");RefreshTransfers();_ = ObservePickedBatch(work);return;
            }
            await SFTPWorkflowUI.Review(dialog.XamlRoot,dialog.RequestedTheme,session,queue,pairs,upload,sync,token,Current,work=>{status.Text=L("批次已提交，隐藏面板后继续；在传输任务中查看。","Batch submitted; it continues when hidden. See Transfer tasks.");RefreshTransfers();_ = ObservePickedBatch(work);},d=>fileSelectionDialog=d);
        }
        catch(OperationCanceledException){if(!closed)status.Text=L("未提交：操作取消或会话、目录发生变化。","Nothing submitted: cancelled or session/directory changed.");}
        catch(Exception ex){if(!closed)status.Text=L("操作失败：","Operation failed: ")+ex.Message;}
        finally{fileSelectionDialog=null;fileSelectionCancellation.Dispose();fileSelectionCancellation=null;pickingFiles=false;modalState?.Invoke(false);}
    }
    Task DownloadSelection()=>RunWorkflow(Workflow.Download);
    async Task ChooseSyncDirection()
    {
        if(openSynchronization!=null)
        {
            if(resolved==null||Listing)return;
            try{openSynchronization(SFTPSyncRootSelection.Resolve(resolved,browserState.Selected));}catch(Exception ex){status.Text=ex.Message;}return;
        }
        var choice=new ComboBox{ItemsSource=new[]{L("本机 → 远端","Local → Remote"),L("远端 → 本机","Remote → Local")},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};
        var form=SFTPWorkflowUI.Dialog(dialog.XamlRoot,dialog.RequestedTheme,L("同步目录","Synchronize directory"),choice,L("选择本机目录…","Choose local folder…"));
        modalState?.Invoke(true);ContentDialogResult result;try{result=await AccessibleUI.ShowAsync(form);}finally{modalState?.Invoke(false);}if(result==ContentDialogResult.Primary)await RunWorkflow(choice.SelectedIndex==0?Workflow.SyncUpload:Workflow.SyncDownload);
    }
}
