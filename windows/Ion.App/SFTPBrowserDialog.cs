using static Ion.Platform.UILanguage;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    readonly SSHSession session;
    readonly nint ownerWindow;
    readonly string journalDirectory;
    readonly SFTPTransferQueue queue;
    readonly bool ownsQueue;
    readonly Action? openTransfers;
    readonly Action<string>? openSynchronization;
    readonly Action<bool>? modalState;
    List<SFTPTransfer> transfers=>queue.Snapshot.Select(x=>x.Transfer).ToList();
    readonly TextBlock summary=new(){Text=L("暂无传输任务","No transfers"),TextWrapping=TextWrapping.Wrap};
    readonly TextBox filter=new(){PlaceholderText=L("筛选文件…","Filter files…")};
    readonly SFTPBrowserState browserState=new();
    bool attached;
    public bool Busy=>queue.Busy;
    public SSHSession Session=>session;
    readonly TextBlock batchStatus=new() {TextWrapping=TextWrapping.Wrap};
    readonly DispatcherTimer transferTimer=new() {Interval=TimeSpan.FromMilliseconds(250)};
    readonly ContentDialog dialog;
    readonly TextBox path=new() { Header=L("远端 POSIX 路径（与终端 cwd 独立）","Remote POSIX path (independent of terminal cwd)"),Text=".",MaxLength=16384 };
    readonly ListView entries=new() { Height=300,SelectionMode=ListViewSelectionMode.Extended };
    readonly TextBlock status=new() {TextWrapping=TextWrapping.Wrap};
    readonly Button go=new() {Content=L("打开 / 刷新","Open / refresh")},up=new() {Content=L("上一级","Parent directory")},enter=new() {Content=L("进入所选目录","Enter selected directory")},cancel=new() {Content=L("取消读取","Cancel listing"),IsEnabled=false};
    readonly CancellationTokenSource lifetime=new();
    CancellationTokenSource? operation;
    Task? current;
    string? resolved;
    bool closed,panelVisible,updatingPath,pathDraft;
    readonly CheckBox followTerminal=new(){Content=L("跟随终端","Follow terminal"),IsChecked=true};
    readonly TextBlock directoryHint=new(){TextWrapping=TextWrapping.Wrap,MaxLines=3,TextTrimming=TextTrimming.CharacterEllipsis};
    sealed record Navigation(long Id,string Target,bool Automatic,long ReportRevision);
    Navigation? pendingNavigation,activeNavigation;
    long navigationRevision;
    readonly Microsoft.UI.Dispatching.DispatcherQueue dispatcher=Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
    public SFTPBrowserDialog(XamlRoot root,ElementTheme theme,SSHSession session,string journalDirectory,nint ownerWindow=0,SFTPTransferQueue? sharedQueue=null,Action? openTransfers=null,Action<bool>? modalState=null,Action<string>? openSynchronization=null)
    {
        this.openSynchronization=openSynchronization;
        this.session=session;this.journalDirectory=journalDirectory;this.ownerWindow=ownerWindow;this.queue=sharedQueue??new(session,journalDirectory);ownsQueue=sharedQueue==null;this.openTransfers=openTransfers;this.modalState=modalState;
        entries.SelectionChanged+=(_,_)=>SelectionChanged();transferTimer.Tick+=(_,_)=>RefreshTransfers();
        var pickers=new FlowPanel{Spacing=8};var pickUpload=new Button{Content=L("上传…","Upload…")};pickDownload=new(){Content=L("下载…","Download…")};pickers.Children.Add(pickUpload);pickers.Children.Add(pickDownload);
        pickUpload.Click+=async(_,_)=>await RunWorkflow(Workflow.Upload);pickDownload.Click+=async(_,_)=>await DownloadSelection();
        if(ownerWindow==0)pickers.Visibility=Visibility.Collapsed;
        entries.Height=double.NaN;entries.MinHeight=80;path.Header=null;path.PlaceholderText=L("远端路径","Remote path");enter.Visibility=Visibility.Collapsed;
        var browse=new Grid{RowSpacing=8};
        foreach(var height in new[]{GridLength.Auto,GridLength.Auto,GridLength.Auto,GridLength.Auto,GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto,GridLength.Auto})browse.RowDefinitions.Add(new(){Height=height});
        var followRow=new FlowPanel{Spacing=8};foreach(var control in new UIElement[]{followTerminal,hiddenFiles})followRow.Children.Add(control);
        hiddenFiles.Checked+=(_,_)=>{browserState.ShowHidden=true;RefreshVisibleEntries();};hiddenFiles.Unchecked+=(_,_)=>{browserState.ShowHidden=false;RefreshVisibleEntries();};
        UIElement[] contents=[BuildNavigationRow(new()),followRow,directoryHint,pickers,BuildFilterRow(),BuildFileList(),BuildSelectionFooter(),BuildTaskFooter()];
        for(int i=0;i<contents.Length;i++){Grid.SetRow((FrameworkElement)contents[i],i);browse.Children.Add(contents[i]);}
        dialog=new(){XamlRoot=root,RequestedTheme=theme,Title=L("远程文件","Remote files"),CloseButtonText=L("关闭","Close"),Content=browse};
        followTerminal.Checked+=(_,_)=>{RefreshDirectoryHint();FollowDirectory();};followTerminal.Unchecked+=(_,_)=>{CancelFollowListing();RefreshDirectoryHint();};
        path.TextChanged+=(_,_)=>
        {
            if(updatingPath||closed||path.FocusState==FocusState.Unfocused)return;
            pathDraft=path.Text!=resolved;if(!pathDraft)return;
            InvalidatePickedFiles();pendingNavigation=null;navigationRevision++;operation?.Cancel();
        };
        path.LostFocus+=(_,_)=>{if(!pathDraft)return;pathDraft=false;updatingPath=true;try{path.Text=resolved??".";}finally{updatingPath=false;}FollowDirectory();};
        session.RemoteDirectory.Changed+=DirectoryChanged;RefreshDirectoryHint();filter.TextChanging+=(_,_)=>FilterEntries();
        path.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Enter){Begin(path.Text);e.Handled=true;}};
        InitializeBrowserInteractions(pickers);AccessibleUI.Prepare(dialog);dialog.Resources["ContentDialogMaxWidth"]=900d;
        go.Click+=(_,_)=>RefreshCurrentDirectory();
        up.Click+=(_,_)=> { if(resolved!=null) Begin(SFTPPath.Parent(resolved)); };
        enter.Click+=(_,_)=>Enter();
        entries.DoubleTapped+=(_,e)=>{if(EntryAt(e.OriginalSource) is {} item)OpenEntry(item);e.Handled=true;};
        cancel.Click+=(_,_)=> {operation?.Cancel();status.Text=L("正在取消；等待已发出的协议请求收尾。","Cancelling; waiting for outstanding protocol requests.");};
        dialog.Opened+=(_,_)=> {panelVisible=true;transferTimer.Start();FollowDirectory();if(resolved==null&&pendingNavigation==null&&activeNavigation==null)Begin(".",manual:false);};
    }
    long listedDirectoryVersion;
    void RefreshTransfers()
    {
        if(panelVisible&&resolved!=null&&!Listing&&!pickingFiles&&path.FocusState==FocusState.Unfocused&&queue.DirectoryVersion(resolved)!=listedDirectoryVersion){listedDirectoryVersion=queue.DirectoryVersion(resolved);Begin(resolved,manual:false);}
        var items=queue.Snapshot;
        int active=items.Count(t=>!t.Transfer.Result.IsCompleted);var last=items.LastOrDefault().Transfer?.Progress;
        summary.Text=queue.Conflicts.Length>0?global::Ion.Platform.UILanguage.F($"{queue.Conflicts.Length} 项冲突等待确认 · 打开传输任务处理",$"{queue.Conflicts.Length} conflicts waiting · Open Transfers"):active==0&&queue.PendingBatches>0?global::Ion.Platform.UILanguage.F($"{queue.PendingBatches} 个批量任务准备中",$"{queue.PendingBatches} batches pending"):active>0?global::Ion.Platform.UILanguage.F($"{active} 个传输进行中 · 隐藏面板后继续",$"{active} transfers active · continue when hidden"):last==null?L("暂无传输任务","No transfers"):L("最近任务：","Latest: ")+Phase(last.Phase)+(last.Error==null?"":" · "+last.Error);
    }
    void FilterEntries(){browserState.Filter=filter.Text;RefreshVisibleEntries();}
    static string Phase(string phase)=>phase switch {"HashingSource"=>L("计算源文件指纹","Fingerprinting source"),"CheckingPartial"=>L("校验已有片段","Validating fragments"),"Queued"=>L("等待","Queued"),"Connecting"=>L("准备","Preparing"),"Transferring"=>L("传输中","Transferring"),"Verifying"=>L("校验中","Verifying"),"CommitPending"=>L("提交中","Committing"),"Completed"=>L("完成","Completed"),"Cancelled"=>L("已取消","Cancelled"),"OutcomeUnknown"=>L("结果未知，请先核对目标","Outcome unknown; verify target first"),"Failed"=>L("失败","Failed"),_=>phase};
    void Enter()
    {
        if(resolved==null || browserState.Selected is not [var entry]) return;
        if(!entry.IsDirectory || entry.IsSymbolicLink) {status.Text=L("只能进入明确的目录；本阶段不跟随符号链接。","Only explicit directories can be entered; symbolic links are not followed.");return;}
        Begin(SFTPPath.Join(resolved,entry.Name));
    }
    void DirectoryChanged()=>dispatcher.TryEnqueue(()=>{if(closed)return;RefreshDirectoryHint();FollowDirectory();});
    void RefreshDirectoryHint()
    {
        var report=session.RemoteDirectory.Current;
        string label=report.State switch
        {
            "disabled"=>L("跟随终端（未启用）","Follow terminal (setup required)"),
            "waiting" when session.RemoteDirectory.AutomaticPreparation=>L("跟随终端（初始化中）","Follow terminal (initializing)"),
            "waiting"=>L("跟随终端（等待启用）","Follow terminal (awaiting setup)"),
            "suspended"=>L("跟随终端（环境暂停）","Follow terminal (environment paused)"),
            _=>L("跟随终端","Follow terminal")
        };
        if(followTerminal.Content is TextBlock content)content.Text=label;else followTerminal.Content=label;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(followTerminal,label);
        string text=report.State switch
        {
            "ready"=>L("终端目录：","Terminal directory: ")+SFTPEntry.DisplayText(report.Path!),
            "waiting" when session.RemoteDirectory.AutomaticPreparation=>L("正在初始化远端目录上报，等待提示符。","Initializing remote directory reporting; waiting for its prompt."),
            "waiting"=>L("请在当前 SSH 终端粘贴并执行启用命令，等待目录报告。","Paste and execute the setup command in the current SSH terminal, then wait for its directory report."),
            "busy"=>L("跟随暂停，文件仍属原 SSH 连接；等待外层提示符。","Following paused. Files remain on the original SSH connection until its outer prompt returns."),
            "suspended"=>L("嵌套环境中已暂停，请手动浏览。","Suspended in a nested environment; browse manually."),
            "closed"=>L("SSH 已结束，目录跟随已停止。","SSH ended; directory following stopped."),
            _=>L("尚未启用：更多 → 复制目录跟随启用命令 → 在终端粘贴执行。重连后需重新启用。","Not enabled: More → Copy directory reporting setup command → paste and execute in the terminal. Repeat after reconnecting.")
        };
        directoryHint.Visibility=followTerminal.IsChecked==true&&report.State is "disabled" or "waiting" or "suspended"?Visibility.Visible:Visibility.Collapsed;
        ToolTipService.SetToolTip(followTerminal,text);
        directoryHint.Text=(followTerminal.IsChecked==true?"":L("手动浏览 · ","Manual browsing · "))+text;
    }
    internal string PrepareDirectoryReporting()
    {
        if(closed||!session.Running||!session.Ready.IsCompletedSuccessfully)throw new IOException("Connected SSH required.");
        string command=session.RemoteDirectory.PrepareShellCommand();followTerminal.IsChecked=true;RefreshDirectoryHint();return command;
    }
    void CancelFollowListing()
    {
        if(pendingNavigation?.Automatic==true){pendingNavigation=null;navigationRevision++;}
        if(activeNavigation?.Automatic==true){navigationRevision++;operation?.Cancel();}
    }
    void FollowDirectory()
    {
        var report=session.RemoteDirectory.Current;
        if(pathDraft)return;
        if(!panelVisible||followTerminal.IsChecked!=true||report is not {State:"ready",Path:{} target}){CancelFollowListing();return;}
        if(target==resolved)
        {if(pendingNavigation?.Automatic==true){pendingNavigation=null;navigationRevision++;}
            if(activeNavigation?.Automatic==true){navigationRevision++;operation?.Cancel();}
            if(LastFailedDirectory!=null){LastFailedDirectory=null;status.Text=L("已回到当前浏览目录。","Returned to the current browser directory.");}return;}
        if(pendingNavigation is {Automatic:true} pending&&pending.Target==target&&pending.ReportRevision==report.Revision)return;
        if(activeNavigation is {Automatic:true} active&&active.Id==navigationRevision&&active.Target==target&&active.ReportRevision==report.Revision)return;
        Begin(target,automatic:true,manual:false);
    }
    void RefreshCurrentDirectory(){if(resolved!=null)Begin(resolved,manual:false);}
    void Begin(string target,bool automatic=false,bool manual=true)
    {
        if(closed)return;
        InvalidatePickedFiles();
        if(manual){pathDraft=false;followTerminal.IsChecked=false;}
        pendingNavigation=new(++navigationRevision,target,automatic,session.RemoteDirectory.Current.Revision);
        operation?.Cancel();
        if(current is not {IsCompleted:false})current=DrainNavigation();
    }
    async Task DrainNavigation()
    {
        while(!closed&&pendingNavigation is {} next)
        {pendingNavigation=null;activeNavigation=next;await Load(next);activeNavigation=null;}
    }
    async Task Load(Navigation request)
    {
        long observedDirectoryVersion=queue.DirectoryVersion(request.Target);
        go.IsEnabled=up.IsEnabled=enter.IsEnabled=false;cancel.IsEnabled=true;
        operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);status.Text=L("读取中…","Reading…");

        try
        {
            var listing=await session.ListDirectoryAsync(request.Target,operation.Token);
            var report=session.RemoteDirectory.Current;
            if(closed||request.Id!=navigationRevision||request.Automatic&&(!panelVisible||followTerminal.IsChecked!=true||report.State!="ready"||report.Path!=request.Target||report.Revision!=request.ReportRevision))return;
            LastFailedDirectory=null;pathDraft=false;resolved=listing.Path;listedDirectoryVersion=observedDirectoryVersion;updatingPath=true;try{path.Text=listing.Path;}finally{updatingPath=false;}browserState.Commit(listing);filter.Text=browserState.Filter;RefreshVisibleEntries();status.Text="";
        }
        catch(Exception ex) {if(!closed&&request.Id==navigationRevision){if(ex is not OperationCanceledException)LastFailedDirectory=request.Target;status.Text=ex is OperationCanceledException?L("目录读取已取消，SSH 终端继续运行。","Listing cancelled; SSH terminal continues."):ex.Message;}}
        finally {operation.Dispose();operation=null;if(!closed){go.IsEnabled=up.IsEnabled=enter.IsEnabled=true;cancel.IsEnabled=false;}}
    }
    public UIElement Attach()
    {
        if(closed)throw new ObjectDisposedException(nameof(SFTPBrowserDialog));
        panelVisible=true;
        if(!attached){attached=true;var content=(UIElement)dialog.Content;dialog.Content=null;Surface=content;}
        FollowDirectory();if(resolved==null&&pendingNavigation==null&&activeNavigation==null)Begin(".",manual:false);
        transferTimer.Start();RefreshTransfers();return Surface!;
    }
    UIElement? Surface;
    internal bool Listed=>resolved!=null;
    internal string? DirectoryPath=>resolved;
    internal Task QueueFile(bool upload,string local,string remote)=>queue.EnqueueAsync(upload,local,remote,"Acceptance");
    internal (SFTPTransfer Transfer,string Label)[] Transfers=>queue.Snapshot;
    internal void Navigate(string target)=>Begin(target);
    internal bool FollowsTerminalDirectory {get=>followTerminal.IsChecked==true;set=>followTerminal.IsChecked=value;}
    internal bool Listing=>current is {IsCompleted:false};
    internal string ListingStatus=>status.Text;
    internal string? LastFailedDirectory {get;private set;}
    internal void CancelTransfers()=>queue.CancelAll();
    internal async Task<Task> StartBatchAcceptance(string local,string remote)
    {
        var plan=await session.PlanBatchAsync(true,[new(local,remote)]);
        return queue.EnqueueBatchAsync(plan,SFTPConflictChoice.Stop,"Acceptance batch");
    }
    public void Hide(){InvalidatePickedFiles();panelVisible=false;CancelFollowListing();transferTimer.Stop();if(Surface is FrameworkElement {Parent:Panel parent})parent.Children.Remove(Surface);}
    public async Task StopAsync()
    {
        if(closed)return;foreach(var preview in previewWindows.Values.ToArray())preview.Window.Close();InvalidatePickedFiles();closed=true;session.RemoteDirectory.Changed-=DirectoryChanged;pendingNavigation=null;navigationRevision++;transferTimer.Stop();lifetime.Cancel();
        if(ownsQueue)await queue.DisposeAsync();if(current!=null)await current;lifetime.Dispose();
    }
    public async Task ShowAsync(Func<ContentDialog,Task>? present=null)
    {
        try {AccessibleUI.Prepare(dialog);AccessibleUI.Status(status,L("目录状态","Directory status"));AccessibleUI.Status(batchStatus,L("批量状态","Batch status"));if(present!=null){panelVisible=true;transferTimer.Start();FollowDirectory();if(resolved==null&&pendingNavigation==null&&activeNavigation==null)Begin(".",manual:false);await present(dialog);}else await AccessibleUI.ShowAsync(dialog);}
        finally {await StopAsync();}
    }
}
