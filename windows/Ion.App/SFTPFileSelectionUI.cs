using Ion.Platform;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    long fileSelectionRevision;
    bool pickingFiles;
    CancellationTokenSource? fileSelectionCancellation;
    ContentDialog? fileSelectionDialog;
    void InvalidatePickedFiles(){fileSelectionRevision++;fileSelectionCancellation?.Cancel();fileSelectionDialog?.Hide();}
    bool SelectionContextValid(long revision,string directory)=>!closed&&panelVisible&&session.Running&&session.Ready.IsCompletedSuccessfully&&revision==fileSelectionRevision&&resolved==directory;
    async Task ObservePickedBatch(Task<SFTPBatchResult> work)
    {
        void Report(string message){if(!closed){status.Text=message;batchStatus.Text=message;}}
        try{var result=await work;Report(global::Ion.Platform.UILanguage.F($"文件批次完成：成功 {result.Completed}，跳过 {result.Skipped}。",$"File batch complete: {result.Completed} succeeded, {result.Skipped} skipped."));}
        catch(OperationCanceledException){Report(L("文件批次已取消，已完成文件保留。","File batch cancelled; completed files retained."));}
        catch(Exception ex){Report(L("文件批次停止：","File batch stopped: ")+ex.Message);}
        finally{if(!closed)RefreshTransfers();}
    }
}
