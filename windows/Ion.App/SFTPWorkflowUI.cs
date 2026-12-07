using System.Collections.Immutable;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;

namespace Ion.App;

static class SFTPWorkflowUI
{
    internal static async Task<ContentDialogResult> Show(ContentDialog dialog,CancellationToken token,Action<ContentDialog?>? observe=null)
    {
        token.ThrowIfCancellationRequested();observe?.Invoke(dialog);
        var dispatcher=dialog.DispatcherQueue;bool showing=true;
        using var cancel=token.Register(()=>dispatcher.TryEnqueue(()=>{if(showing)dialog.Hide();}));
        try{var result=await AccessibleUI.ShowAsync(dialog);token.ThrowIfCancellationRequested();return result;}
        finally{showing=false;observe?.Invoke(null);}
    }
    internal static ContentDialog Dialog(XamlRoot root,ElementTheme theme,string title,UIElement body,string primary)=>new(){XamlRoot=root,RequestedTheme=theme,Title=title,Content=new ScrollViewer{Content=body},PrimaryButtonText=primary,CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Close};
    internal static async Task<ImmutableArray<SFTPBatchSelection>?> PickMixed(XamlRoot root,ElementTheme theme,nint owner,string remote,CancellationToken token,Action<ContentDialog?>? observe=null)
    {
        var paths=new List<string>();var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=L("选择文件和文件夹，可多次添加。上传到：","Add files and folders, including mixed selections. Upload to: ")+SFTPEntry.DisplayText(remote),TextWrapping=TextWrapping.Wrap});
        var row=new FlowPanel{Spacing=8};var files=new Button{Content=L("添加文件…","Add files…")};var folder=new Button{Content=L("添加文件夹…","Add folder…")};var clear=new Button{Content=L("清空","Clear")};row.Children.Add(files);row.Children.Add(folder);row.Children.Add(clear);body.Children.Add(row);
        var selected=new ListView{Height=180,SelectionMode=ListViewSelectionMode.Single};body.Children.Add(selected);var remove=new Button{Content=L("移除所选","Remove selected")};body.Children.Add(remove);var notice=new TextBlock{TextWrapping=TextWrapping.Wrap};body.Children.Add(notice);
        var dialog=Dialog(root,theme,L("选择上传来源","Choose upload sources"),body,L("加入传输","Add to transfers"));bool selecting=false;
        void Refresh(){selected.ItemsSource=paths.Select(SFTPEntry.DisplayName).ToArray();dialog.IsPrimaryButtonEnabled=paths.Count>0&&!selecting;files.IsEnabled=folder.IsEnabled=clear.IsEnabled=remove.IsEnabled=!selecting;notice.Text=global::Ion.Platform.UILanguage.F($"已选 {paths.Count} / 64 个来源；不跟随链接。",$"{paths.Count} / 64 sources selected; links are not followed.");}
        async Task Add(bool many)
        {
            if(selecting)return;selecting=true;Refresh();
            try
            {
                IEnumerable<string> additions;
                if(many){var picker=new Windows.Storage.Pickers.FileOpenPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,owner);picker.FileTypeFilter.Add("*");additions=(await picker.PickMultipleFilesAsync()).Select(f=>f.Path);}
                else{var picker=new Windows.Storage.Pickers.FolderPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,owner);picker.FileTypeFilter.Add("*");var picked=await picker.PickSingleFolderAsync();additions=picked==null?[]:[picked.Path];}
                token.ThrowIfCancellationRequested();var proposed=paths.Concat(additions).ToArray();if(proposed.Length>0)_=SFTPWorkflowSelection.Upload(remote,proposed);paths.Clear();paths.AddRange(proposed);selecting=false;Refresh();
            }
            catch(OperationCanceledException){dialog.Hide();}
            catch(Exception ex){selecting=false;Refresh();notice.Text=L("未添加：","Nothing added: ")+ex.Message;}
            finally{selecting=false;}
        }
        files.Click+=async(_,_)=>await Add(true);folder.Click+=async(_,_)=>await Add(false);clear.Click+=(_,_)=>{paths.Clear();Refresh();};remove.Click+=(_,_)=>{if(selected.SelectedIndex>=0)paths.RemoveAt(selected.SelectedIndex);Refresh();};
        dialog.PrimaryButtonClick+=(_,e)=>{if(selecting||paths.Count==0)e.Cancel=true;};Refresh();
        return await Show(dialog,token,observe)==ContentDialogResult.Primary?SFTPWorkflowSelection.Upload(remote,paths):null;
    }
    internal static async Task Review(XamlRoot root,ElementTheme theme,SSHSession session,SFTPTransferQueue queue,ImmutableArray<SFTPBatchSelection> pairs,bool upload,bool sync,CancellationToken token,Func<bool> current,Action<Task<SFTPBatchResult>> accepted,Action<ContentDialog?>? observe=null)
    {
        var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=session.FileEndpointLabel,TextWrapping=TextWrapping.Wrap});body.Children.Add(new TextBlock{Text=(upload?L("本机 → 远端","Local → remote"):L("远端 → 本机","Remote → local"))+"\n"+string.Join("\n",pairs.Select(p=>SFTPEntry.DisplayText(p.LocalPath)+" ↔ "+SFTPEntry.DisplayText(p.RemotePath))),MaxLines=5,TextTrimming=TextTrimming.CharacterEllipsis,TextWrapping=TextWrapping.Wrap});
        var notice=new TextBlock{Text=L("正在扫描，尚未写入目标…","Scanning; destinations have not been modified…"),TextWrapping=TextWrapping.Wrap};body.Children.Add(notice);
        var mappings=new ListView{Height=220,SelectionMode=ListViewSelectionMode.None};mappings.ItemTemplate=(DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("""<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><TextBlock Text="{Binding}" TextWrapping="Wrap" IsTextSelectionEnabled="True" Padding="0,4"/></DataTemplate>""");body.Children.Add(mappings);
        var policy=new ComboBox{Header=L("遇到已有或变化文件","Existing or changed files"),ItemsSource=new[]{L("停止，不覆盖","Stop without overwriting"),L("跳过已有/变化文件","Skip existing/changed files"),L("保留两份，使用新文件名","Keep both using a new file name")},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};body.Children.Add(policy);
        body.Children.Add(new TextBlock{Text=sync?L("单向同步：相同文件跳过，目标独有项保留，不镜像删除。提交前会重新比对来源与目标；大目录可取消。","One-way sync: skip identical files, retain target-only entries, never mirror-delete. Sources and destinations are compared again before execution; scanning can be cancelled."):L("递归传输会保留空目录，不跟随链接，不覆盖已有文件。超出扫描限制时停止且不提交。","Recursive transfer retains empty folders, rejects links and never overwrites files. Oversized scans stop without submission."),TextWrapping=TextWrapping.Wrap});
        var dialog=Dialog(root,theme,sync?L("预览目录同步","Review directory synchronization"):L("预览递归传输","Review recursive transfer"),body,L("确认提交","Submit transfer"));dialog.IsPrimaryButtonEnabled=false;
        using var scan=CancellationTokenSource.CreateLinkedTokenSource(token);SFTPBatchPlan? batch=null;SFTPSyncPlan? synchronization=null;int conflicts=0;bool open=true,scanActive=true;
        void Primary()=>dialog.IsPrimaryButtonEnabled=open&&current()&&!scan.IsCancellationRequested&&batch!=null&&(conflicts==0||policy.SelectedIndex!=0);
        policy.SelectionChanged+=(_,_)=>Primary();dialog.PrimaryButtonClick+=(_,e)=>{Primary();if(!dialog.IsPrimaryButtonEnabled)e.Cancel=true;};
        async Task Scan()
        {
            try
            {
                var progress=new Progress<SFTPScanProgress>(p=>{if(open&&scanActive&&!scan.IsCancellationRequested)notice.Text=global::Ion.Platform.UILanguage.F($"正在检查：{p.Objects} 项，{p.Bytes:N0} B\n{p.Current}",$"Checking: {p.Objects} objects, {p.Bytes:N0} B\n{p.Current}");});
                if(sync){synchronization=await session.PlanSyncAsync(upload,pairs[0].LocalPath,pairs[0].RemotePath,scan.Token,progress);batch=synchronization.Batch;conflicts=synchronization.Items.Count(i=>i.Action==SFTPSyncAction.Changed);}
                else{batch=await session.PlanBatchAsync(upload,pairs,scan.Token,progress);conflicts=batch.Conflicts;}
                scan.Token.ThrowIfCancellationRequested();if(!open||!current()){batch=null;return;}
                notice.Text=global::Ion.Platform.UILanguage.F($"预览完成：{synchronization?.Items.Length??batch.Items.Length} 项（含目录），{batch.Bytes:N0} B；需选择策略的冲突 {conflicts} 项。",$"Preview ready: {synchronization?.Items.Length??batch.Items.Length} objects including folders, {batch.Bytes:N0} B; {conflicts} conflicts require a policy.");
                if(synchronization!=null)notice.Text+="\n"+string.Join(" · ",new[]{SFTPSyncAction.CopyNew,SFTPSyncAction.Identical,SFTPSyncAction.Changed,SFTPSyncAction.TargetOnly}.Select(action=>SyncAction(action)+": "+synchronization.Items.Count(i=>i.Action==action)));
                mappings.ItemsSource=synchronization!=null?synchronization.Items.Select(i=>SyncAction(i.Action)+" · "+SFTPEntry.DisplayText(i.RelativePath)+$" · {i.Bytes:N0} B").ToArray():batch.Items.Select(i=>(i.Directory?L("目录 · ","Folder · "):L("文件 · ","File · "))+SFTPEntry.DisplayText(i.LocalPath)+" ↔ "+SFTPEntry.DisplayText(i.RemotePath)+(i.Conflict?L(" · 已存在"," · Exists"):"")).ToArray();Primary();
            }
            catch(OperationCanceledException){batch=null;}
            catch(Exception ex){batch=null;if(open)notice.Text=L("扫描失败，未提交：","Scan failed; nothing submitted: ")+ex.Message;}
            finally{scanActive=false;}
        }
        var showing=Show(dialog,token,observe);var scanning=Scan();ContentDialogResult result;
        try{result=await showing;}finally{open=false;scan.Cancel();await scanning;}
        if(result!=ContentDialogResult.Primary)return;token.ThrowIfCancellationRequested();if(!current()||batch==null)throw new OperationCanceledException();
        var choice=(SFTPConflictChoice)policy.SelectedIndex;string label=(sync?L("目录同步","Directory sync"):L("递归传输","Recursive transfer"))+(upload?L(" · 上传"," · Upload"):L(" · 下载"," · Download"));
        accepted(synchronization!=null?queue.EnqueueSyncAsync(synchronization,choice,label):queue.EnqueueBatchAsync(batch,choice,label));
    }
    internal static string SyncAction(SFTPSyncAction action)=>action switch{SFTPSyncAction.Directory=>L("目录","Folder"),SFTPSyncAction.CopyNew=>L("新增","New"),SFTPSyncAction.Identical=>L("相同，跳过","Identical; skip"),SFTPSyncAction.Changed=>L("变化，需选择","Changed; choose policy"),_=>L("目标独有，保留","Target only; retained")};
    internal static async Task Recover(XamlRoot root,ElementTheme theme,SSHSession session,SFTPTransferQueue queue,string journals,CancellationToken token,Action<string> report,Action<ContentDialog?>? observe=null)
    {
        var body=new StackPanel{Spacing=12};body.Children.Add(new TextBlock{Text=session.FileEndpointLabel,TextWrapping=TextWrapping.Wrap});var list=new ListView{Height=180,SelectionMode=ListViewSelectionMode.Single};body.Children.Add(list);var detail=new TextBlock{TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true};body.Children.Add(detail);body.Children.Add(new TextBlock{Text=L("最多扫描2048条日志，优先显示可尝试恢复的200条。候选不保证可恢复；确认后重新校验身份、主机密钥、源与片段。结果待核验和已完成项不能直接恢复。不会删除日志或覆盖目标。","Scans up to 2048 journals and prioritizes up to 200 recovery candidates. Eligibility is provisional; endpoint, host key, source and fragment are rechecked. Completed or uncertain outcomes cannot be resumed directly. Journals are retained and targets are never overwritten."),TextWrapping=TextWrapping.Wrap});
        var dialog=Dialog(root,theme,L("恢复未完成传输","Recover unfinished transfers"),body,L("校验并恢复","Validate and resume"));dialog.IsPrimaryButtonEnabled=false;bool open=true;using var load=CancellationTokenSource.CreateLinkedTokenSource(token);
        list.SelectionChanged+=(_,_)=>{if(list.SelectedItem is SFTPRecoveryCandidate c){detail.Text=(c.Upload==true?L("上传","Upload"):L("下载","Download"))+"\n"+SFTPEntry.DisplayText(c.LocalPath)+"\n"+SFTPEntry.DisplayText(c.RemotePath)+"\n"+SFTPTransferCenter.Phase(c.Phase)+"\n"+Reason(c.Reason);dialog.IsPrimaryButtonEnabled=c.Eligible;}else dialog.IsPrimaryButtonEnabled=false;};
        dialog.PrimaryButtonClick+=(_,e)=>{if(list.SelectedItem is not SFTPRecoveryCandidate{Eligible:true})e.Cancel=true;};
        async Task Read(){try{var found=await session.FindRecoveriesAsync(journals,load.Token);if(!open||load.IsCancellationRequested)return;var active=queue.Snapshot.Where(t=>!t.Transfer.Result.IsCompleted).Select(t=>t.Transfer.Progress.JournalPath).ToHashSet();list.ItemsSource=found.Select(c=>active.Contains(c.RecordPath)?c with{Eligible=false,Reason="Already active"}:c).ToArray();detail.Text=found.Length==0?L("没有可列出的恢复记录。","No recovery journals found."):L("请选择记录查看路径、状态和可恢复性。","Select a record to inspect paths, status and eligibility.");}catch(OperationCanceledException){}catch(Exception ex){if(open)detail.Text=L("读取失败：","Read failed: ")+ex.Message;}}
        var showing=Show(dialog,token,observe);var reading=Read();ContentDialogResult result;try{result=await showing;}finally{open=false;load.Cancel();await reading;}
        if(result!=ContentDialogResult.Primary||list.SelectedItem is not SFTPRecoveryCandidate{Eligible:true} selected)return;token.ThrowIfCancellationRequested();
        var transfer=await queue.RecoverAsync(selected.RecordPath,L("校验恢复","Validated recovery"));report(L("恢复任务已提交，结果请查看传输任务窗口。","Recovery submitted. Check the transfer window for the final result."));_ = Observe();
        async Task Observe(){try{await transfer.Result;}catch(Exception ex){report(L("恢复停止：","Recovery stopped: ")+ex.Message);}}
    }
    static string Reason(string reason)=>reason switch{"Different verified endpoint"=>L("不是当前已验证端点","Not the current verified endpoint"),"Inspect destination before retry"=>L("结果待核验，请先检查目标","Outcome uncertain; inspect the destination first"),"Already completed"=>L("已经完成","Already completed"),"Already active"=>L("任务正在执行","Task already active"),"Replacement requires new decision"=>L("替换任务需重新提交并确认冲突，不能复用旧覆盖授权","Replacement requires a new submission and conflict decision"),"Unsupported record version"=>L("记录版本不受支持","Unsupported record version"),"Invalid record identity"=>L("记录身份无效","Invalid record identity"),"Not resumable"=>L("该状态不能恢复","This state cannot be resumed"),"Unreadable or unsafe record"=>L("记录无法安全读取","Record cannot be read safely"),""=>L("可以尝试校验恢复","Available for validated recovery"),_=>L("记录不适用于直接恢复：","Record cannot be resumed directly: ")+reason};
}
