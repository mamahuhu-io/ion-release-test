using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;

public sealed record SFTPSyncPreviewRow(string Action,string Path,string Reason,string Size,SFTPSyncItem Item,bool CanCompare);

sealed class SFTPDirectorySyncWindow
{
    readonly Window window=new(){Title=L("文件夹同步","Folder synchronization")};
    readonly Grid surface=new(),body=new(){Padding=new Thickness(20,12,20,16),RowSpacing=10};
    readonly SSHSession session;readonly string remote;readonly SFTPTransferQueue queue;readonly Action openTransfers,onClose;
    readonly SFTPTransferWindowChrome chrome;
    readonly SFTPHighlighter? highlighter;
    readonly ComboBox direction=new(){ItemsSource=new[]{L("本机 → 远端","Local → Remote"),L("远端 → 本机","Remote → Local")},SelectedIndex=0,MinWidth=210};
    readonly TextBlock localPath=new(){Text=L("请选择本地文件夹","Choose a local folder"),TextTrimming=TextTrimming.CharacterEllipsis,IsTextSelectionEnabled=true};
    readonly TextBlock remotePath=new(){TextTrimming=TextTrimming.CharacterEllipsis,IsTextSelectionEnabled=true};
    readonly StackPanel pathRows=new(){Spacing=6};
    Grid localRow=null!,remoteRow=null!;
    readonly TextBlock localLabel=new(),remoteLabel=new(),optionsSummary=new(){TextWrapping=TextWrapping.Wrap,FontSize=12};
    readonly Button choose=new(){Content=L("选择…","Choose…")};
    readonly CheckBox hidden=new(){Content=L("包含隐藏文件","Include hidden files")};
    readonly CheckBox contents=new(){Content=L("比较文件内容（SHA-256）","Compare file contents (SHA-256)")};
    readonly CheckBox mirror=new(){Content=L("镜像目标：删除目标独有项","Mirror target: delete target-only items")};
    readonly TextBox exclusions=new(){Header=L("排除相对路径","Exclude relative paths"),PlaceholderText="cache; build/output"};
    readonly TextBox query=new(){PlaceholderText=L("搜索相对路径…","Search relative paths…"),MinWidth=180};
    readonly CheckBox differences=new(){Content=L("只看差异","Differences only"),IsChecked=true};
    readonly CheckBox deletionsOnly=new(){Content=L("只看删除","Deletions only"),Visibility=Visibility.Collapsed};
    readonly TextBlock summary=new(){TextWrapping=TextWrapping.Wrap,FontSize=12,MaxLines=3},notice=new(){TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,MaxLines=3};
    readonly ListView list=new(){SelectionMode=ListViewSelectionMode.Single,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly Button preview=new(){Content=L("预览差异","Preview differences")},cancel=new(){Content=L("取消扫描","Cancel scan"),Visibility=Visibility.Collapsed},execute=new(){Content=L("执行变更…","Run changes…"),IsEnabled=false},compare=new(){Content=L("查看 / 比较内容…","View / compare contents…"),IsEnabled=false};
    readonly ProgressBar progress=new(){IsIndeterminate=true,Visibility=Visibility.Collapsed};
    readonly DispatcherTimer timer=new(){Interval=TimeSpan.FromMilliseconds(500)};
    readonly Dictionary<Window,SFTPTransferWindowChrome> comparisons=[];
    Grid? themeSource;IReadOnlyDictionary<string,SolidColorBrush>? themeBrushes;
    readonly CancellationTokenSource lifetime=new();
    internal Action<ContentDialog>? DialogObserver;
    Button? localCopy;
    string? local;SFTPSyncPlan? plan;CancellationTokenSource? scan;long generation;bool closed,selecting,submitting;
    internal Window NativeWindow=>window;
    internal IReadOnlyList<Window> ComparisonWindows=>comparisons.Keys.ToArray();
    internal Task CompareFirst(){list.SelectedIndex=0;return Compare();}
    internal void Configure(bool upload,SFTPSyncOptions options){direction.SelectedIndex=upload?0:1;hidden.IsChecked=options.IncludesHidden;contents.IsChecked=options.ComparesContents;mirror.IsChecked=options.DeletesTargetOnly;exclusions.Text=options.Exclusions;}
    internal void Filter(string text,bool onlyDifferences=true){query.Text=text;differences.IsChecked=onlyDifferences;Refresh();}
    internal Task Submit()=>Execute();
    internal SFTPSyncPlan? Plan=>plan;
    internal int VisibleCount=>list.Items.Count;
    internal SFTPDirectorySyncWindow(Window owner,SSHSession session,string remote,SFTPTransferQueue queue,Action openTransfers,Action onClose,SFTPHighlighter? highlighter=null)
    {
        this.session=session;this.remote=remote;this.queue=queue;this.openTransfers=openTransfers;this.onClose=onClose;this.highlighter=highlighter;
        chrome=new(window,owner,surface,body,L("文件夹同步","Folder synchronization"),900,700,680,520);
        foreach(var h in new[]{GridLength.Auto,GridLength.Auto,GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto})body.RowDefinitions.Add(new(){Height=h});
        var controls=new StackPanel{Spacing=8};
        controls.Children.Add(new TextBlock{Text=session.FileEndpointLabel,TextTrimming=TextTrimming.CharacterEllipsis,IsTextSelectionEnabled=true});controls.Children.Add(direction);
        remotePath.Text=SFTPEntry.DisplayText(remote);ToolTipService.SetToolTip(remotePath,remotePath.Text);
        localRow=PathRow(localLabel,localPath,true);remoteRow=PathRow(remoteLabel,remotePath,false);controls.Children.Add(pathRows);
        var options=new StackPanel{Spacing=4};var switches=new FlowPanel{Spacing=12};switches.Children.Add(hidden);switches.Children.Add(contents);options.Children.Add(switches);options.Children.Add(mirror);
        var excludeRow=new Grid{ColumnSpacing=8};excludeRow.ColumnDefinitions.Add(new(){Width=GridLength.Auto});excludeRow.ColumnDefinitions.Add(new());excludeRow.Children.Add(new TextBlock{Text=L("排除路径","Exclude paths"),VerticalAlignment=VerticalAlignment.Center});exclusions.Header=null;Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(exclusions,L("排除相对路径","Exclude relative paths"));Grid.SetColumn(exclusions,1);excludeRow.Children.Add(exclusions);options.Children.Add(excludeRow);
        ToolTipService.SetToolTip(contents,L("读取两端文件进行比较，更准确，但会增加网络流量和扫描时间。","Reads files on both sides; more accurate, but adds traffic and scan time."));
        ToolTipService.SetToolTip(mirror,L("默认保留目标独有项。开启后需另行确认永久删除；取消不会撤销已完成修改。","Off by default. Permanent deletion needs separate confirmation; cancellation does not undo completed changes."));
        ToolTipService.SetToolTip(exclusions,L("分号或换行分隔相对路径；含分号的路径用双引号，内部引号写两次。不支持通配符。","Separate relative paths with semicolons or newlines. Quote paths containing semicolons; double embedded quotes. No wildcards."));
        var expand=new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton{Content=L("更多选项 ▸","More options ▸")};options.Visibility=Visibility.Collapsed;expand.Checked+=(_,_)=>{options.Visibility=Visibility.Visible;expand.Content=L("更多选项 ▾","More options ▾");};expand.Unchecked+=(_,_)=>{options.Visibility=Visibility.Collapsed;expand.Content=L("更多选项 ▸","More options ▸");};var optionHeader=new FlowPanel{Spacing=12};optionHeader.Children.Add(expand);optionHeader.Children.Add(optionsSummary);controls.Children.Add(optionHeader);controls.Children.Add(options);
        var scroll=new ScrollViewer{Name="SynchronizationControls",Content=controls,MaxHeight=285,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};Put(scroll,0);body.SizeChanged+=(_,_)=>scroll.MaxHeight=Math.Max(110,body.ActualHeight-260);
        var filters=new Grid{ColumnSpacing=12};filters.ColumnDefinitions.Add(new());filters.ColumnDefinitions.Add(new(){Width=GridLength.Auto});filters.Children.Add(query);var toggles=new FlowPanel{Spacing=8};toggles.Children.Add(differences);toggles.Children.Add(deletionsOnly);Grid.SetColumn(toggles,1);filters.Children.Add(toggles);Put(filters,1);
        var status=new StackPanel{Spacing=6};status.Children.Add(summary);status.Children.Add(progress);Put(status,2);
        list.ItemTemplate=(DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("""<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><Grid Padding="4,7" ColumnSpacing="12"><Grid.ColumnDefinitions><ColumnDefinition Width="105"/><ColumnDefinition Width="*"/><ColumnDefinition Width="80"/></Grid.ColumnDefinitions><TextBlock Text="{Binding Action}" TextWrapping="Wrap"/><StackPanel Grid.Column="1" Spacing="3"><TextBlock Text="{Binding Path}" ToolTipService.ToolTip="{Binding Path}" TextTrimming="CharacterEllipsis"/><TextBlock Text="{Binding Reason}" TextWrapping="Wrap" FontSize="12" Opacity="0.7"/></StackPanel><TextBlock Grid.Column="2" Text="{Binding Size}" HorizontalAlignment="Right"/></Grid></DataTemplate>""");Put(list,3);
        var footer=new StackPanel{Spacing=8};footer.Children.Add(notice);
        var actions=new Grid{ColumnSpacing=12};actions.ColumnDefinitions.Add(new());actions.ColumnDefinitions.Add(new(){Width=GridLength.Auto});var secondary=new FlowPanel{Spacing=8};foreach(var e in new UIElement[]{preview,cancel,compare})secondary.Children.Add(e);actions.Children.Add(secondary);Grid.SetColumn(execute,1);execute.VerticalAlignment=VerticalAlignment.Bottom;actions.Children.Add(execute);
        if(Application.Current.Resources.TryGetValue("AccentButtonStyle",out var primaryStyle)&&primaryStyle is Style accent)execute.Style=accent;
        footer.Children.Add(actions);Put(footer,4);
        choose.Click+=async(_,_)=>await Choose();preview.Click+=async(_,_)=>await Scan();cancel.Click+=(_,_)=>{Invalidate();notice.Text=L("扫描已取消，目标未修改。","Scan cancelled; target unchanged.");};execute.Click+=async(_,_)=>await Execute();compare.Click+=async(_,_)=>await Compare();
        direction.SelectionChanged+=(_,_)=>Invalidate();foreach(var box in new[]{hidden,contents,mirror}){box.Checked+=(_,_)=>Invalidate();box.Unchecked+=(_,_)=>Invalidate();}exclusions.TextChanged+=(_,_)=>Invalidate();
        deletionsOnly.Checked+=(_,_)=>Refresh();deletionsOnly.Unchecked+=(_,_)=>Refresh();query.TextChanged+=(_,_)=>Refresh();differences.Checked+=(_,_)=>Refresh();differences.Unchecked+=(_,_)=>Refresh();list.SelectionChanged+=(_,_)=>{compare.IsEnabled=!closed&&session.Running&&list.SelectedItem is SFTPSyncPreviewRow r&&r.CanCompare;};
        list.RightTapped+=(_,e)=>{if(list.SelectedItem is SFTPSyncPreviewRow row&&local!=null){var menu=new MenuFlyout();foreach(bool isLocal in new[]{true,false}){var item=new MenuFlyoutItem{Text=isLocal?L("复制本地完整路径","Copy local full path"):L("复制远端完整路径","Copy remote full path")};item.Click+=(_,_)=>Copy(isLocal?plan!.PathsFor(row.Item.RelativePath).Local:plan!.PathsFor(row.Item.RelativePath).Remote);menu.Items.Add(item);}menu.ShowAt(list,e.GetPosition(list));}};
        window.Closed+=(_,_)=>{closed=true;lifetime.Cancel();Invalidate();timer.Stop();foreach(var comparison in comparisons.Keys.ToArray())comparison.Close();chrome.Dispose();onClose();};
        timer.Tick+=(_,_)=>{if(!session.Running){if(plan!=null||scan!=null)Invalidate();notice.Text=L("SSH 连接已结束，请重新连接并打开新的同步窗口。","SSH connection ended. Reconnect and open a new synchronization window.");}UpdateButtons();};timer.Start();Invalidate();AccessibleUI.Prepare(surface);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(direction,L("同步方向","Synchronization direction"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(query,L("筛选同步相对路径","Filter synchronization relative paths"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(list,L("同步差异","Synchronization differences"));AccessibleUI.Status(notice,L("同步状态","Synchronization status"));
        var findShortcut=new Microsoft.UI.Xaml.Input.KeyboardAccelerator{Key=Windows.System.VirtualKey.F,Modifiers=Windows.System.VirtualKeyModifiers.Control};findShortcut.Invoked+=(_,e)=>{query.Focus(FocusState.Keyboard);e.Handled=true;};surface.KeyboardAccelerators.Add(findShortcut);
        surface.KeyDown+=async(_,e)=>{if(e.Key==Windows.System.VirtualKey.Escape&&scan!=null){Invalidate();notice.Text=L("扫描已取消。","Scan cancelled.");e.Handled=true;}else if(e.Key==Windows.System.VirtualKey.F5&&preview.IsEnabled){await Scan();e.Handled=true;}};
    }
    void Put(UIElement element,int row){Grid.SetRow((FrameworkElement)element,row);body.Children.Add(element);}
    Grid PathRow(TextBlock label,TextBlock text,bool isLocal)
    {
        var row=new Grid{ColumnSpacing=8};foreach(var w in new[]{new GridLength(112),new GridLength(1,GridUnitType.Star),GridLength.Auto,new GridLength(84)})row.ColumnDefinitions.Add(new(){Width=w});row.Children.Add(label);Grid.SetColumn(text,1);row.Children.Add(text);
        var copy=new Button{Content=L("复制","Copy")};if(isLocal)localCopy=copy;copy.Click+=(_,_)=>{if(!isLocal||local!=null)Copy(isLocal?local!:remote);};Grid.SetColumn(copy,2);row.Children.Add(copy);if(isLocal){Grid.SetColumn(choose,3);row.Children.Add(choose);}return row;
    }
    static void Copy(string path){var data=new DataPackage();data.SetText(path);Clipboard.SetContent(data);}
    internal void SetLocal(string path){local=path;localPath.Text=SFTPEntry.DisplayText(path);ToolTipService.SetToolTip(localPath,localPath.Text);choose.Content=L("更换…","Change…");Invalidate();}
    async Task Choose()
    {
        if(selecting)return;selecting=true;UpdateButtons();
        try{var picker=new Windows.Storage.Pickers.FolderPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,WinRT.Interop.WindowNative.GetWindowHandle(window));picker.FileTypeFilter.Add("*");var folder=await picker.PickSingleFolderAsync();if(!closed&&folder!=null)SetLocal(folder.Path);}catch(Exception ex){notice.Text=ex.Message;}finally{selecting=false;UpdateButtons();}
    }
    SFTPSyncOptions Options()=>new(hidden.IsChecked==true,contents.IsChecked==true,mirror.IsChecked==true,exclusions.Text);
    void Invalidate(){generation++;scan?.Cancel();scan=null;plan=null;deletionsOnly.IsChecked=false;notice.Text="";Refresh();UpdateButtons();}
    void UpdateButtons()
    {
        bool ready=!closed&&session.Running&&!selecting&&!submitting;
        if(localCopy!=null)localCopy.IsEnabled=local!=null;
        preview.IsEnabled=ready&&local!=null&&scan==null;execute.IsEnabled=ready&&scan==null&&plan is {ChangeCount:>0};choose.IsEnabled=ready;direction.IsEnabled=ready;
        cancel.Visibility=progress.Visibility=scan==null?Visibility.Collapsed:Visibility.Visible;
        bool upload=direction.SelectedIndex==0;
        if(pathRows.Children.Count==0||!ReferenceEquals(pathRows.Children[0],upload?localRow:remoteRow)){pathRows.Children.Clear();pathRows.Children.Add(upload?localRow:remoteRow);pathRows.Children.Add(upload?remoteRow:localRow);}
        localLabel.Text=upload?L("来源 · 本地","Source · Local"):L("目标 · 本地","Target · Local");remoteLabel.Text=upload?L("目标 · 远端","Target · Remote"):L("来源 · 远端","Source · Remote");
        optionsSummary.Text=(contents.IsChecked==true?L("比较 SHA-256 内容","Compare SHA-256 contents"):L("比较大小和时间，未校验内容","Compare size and date; contents not verified"))+" · "+(mirror.IsChecked==true?L("镜像开启：可能永久删除","Mirror on: may permanently delete"):L("保留目标独有项","Retain target-only items"));
    }
    internal async Task Scan()
    {
        if(local==null||scan!=null||closed||!session.Running)return;
        Invalidate();var cancellation=new CancellationTokenSource();scan=cancellation;long stamp=generation;UpdateButtons();notice.Text=L("正在扫描，尚未修改目标…","Scanning; target unchanged…");
        try
        {
            var p=new Progress<SFTPScanProgress>(value=>{if(!closed&&stamp==generation)notice.Text=global::Ion.Platform.UILanguage.F($"正在检查 {value.Objects} 项 · {value.Bytes:N0} B\n",$"Checking {value.Objects} items · {value.Bytes:N0} B\n")+value.Current;});
            var result=await session.PlanSyncAsync(direction.SelectedIndex==0,local,remote,cancellation.Token,p,Options());if(closed||stamp!=generation||!session.Running)return;plan=result;notice.Text=result.ChangeCount==0?L("没有需要执行的变更。","No changes to run."):L("预览完成，请核对变更后执行。","Preview ready. Review changes before running.");Refresh();
        }
        catch(OperationCanceledException){}catch(Exception ex){if(!closed&&stamp==generation)notice.Text=L("扫描失败，未提交：","Scan failed; nothing submitted: ")+ex.Message;}
        finally{if(ReferenceEquals(scan,cancellation))scan=null;cancellation.Dispose();UpdateButtons();}
    }
    void Refresh()
    {
        var all=plan?.Items??[];string q=query.Text;var visible=all.Where(i=>(differences.IsChecked!=true||i.Action is not (SFTPSyncAction.Identical or SFTPSyncAction.TargetOnly or SFTPSyncAction.Excluded)||i.Action==SFTPSyncAction.Directory&&i.Reason=="Create directory")&&i.RelativePath.Contains(q,StringComparison.OrdinalIgnoreCase)).ToArray();
        if(deletionsOnly.IsChecked==true)visible=visible.Where(i=>i.Action==SFTPSyncAction.Delete).ToArray();
        deletionsOnly.Visibility=plan?.DeletionCount>0?Visibility.Visible:Visibility.Collapsed;
        if(differences.IsChecked==true)visible=visible.Where(i=>i.Action!=SFTPSyncAction.Directory||i.Reason=="Create directory").ToArray();
        list.ItemsSource=visible.Select(i=>new SFTPSyncPreviewRow(Action(i.Action),SFTPEntry.DisplayText(i.RelativePath),Reason(i.Reason),i.Action==SFTPSyncAction.Directory?"":$"{i.Bytes:N0} B",i,plan!.CanPreview(i.RelativePath))).ToArray();
        int hiddenChanges=all.Count(IsChange)-visible.Count(IsChange);
        summary.Text=plan==null?L("选择目录后预览差异。","Choose a folder, then preview differences."):string.Join(" · ",new[]{SFTPSyncAction.CopyNew,SFTPSyncAction.Changed,SFTPSyncAction.Delete,SFTPSyncAction.Identical,SFTPSyncAction.TargetOnly,SFTPSyncAction.Excluded}.Select(a=>Action(a)+" "+all.Count(i=>i.Action==a)))+global::Ion.Platform.UILanguage.F($"\n显示 {visible.Length}/{all.Length} 项 · 执行全部 {plan.ChangeCount} 项变更",$"\nShowing {visible.Length}/{all.Length} items · Run all {plan.ChangeCount} changes")+(hiddenChanges>0?global::Ion.Platform.UILanguage.F($"（筛选隐藏 {hiddenChanges} 项变更）",$" ({hiddenChanges} changes hidden by filters)"):"");
        execute.Content=plan==null?L("执行变更…","Run changes…"):global::Ion.Platform.UILanguage.F($"执行 {plan.ChangeCount} 项变更…",$"Run {plan.ChangeCount} changes…");
    }
    static bool IsChange(SFTPSyncItem i)=>i.Action is SFTPSyncAction.CopyNew or SFTPSyncAction.Changed or SFTPSyncAction.Delete||i.Action==SFTPSyncAction.Directory&&i.Reason=="Create directory";
    internal static string Action(SFTPSyncAction a)=>a switch{SFTPSyncAction.Directory=>L("目录","Folder"),SFTPSyncAction.CopyNew=>L("新增","Add"),SFTPSyncAction.Changed=>L("变化","Changed"),SFTPSyncAction.Identical=>L("相同","Unchanged"),SFTPSyncAction.Delete=>L("删除","Delete"),SFTPSyncAction.Excluded=>L("已排除","Excluded"),_=>L("保留","Keep")};
    static string Reason(string r)=>r switch{"Create directory"=>L("将创建目录","Create directory"),"Existing directory"=>L("已有目录","Existing directory"),"Missing from target"=>L("目标中不存在","Missing from target"),"Same comparison result"=>L("比较结果相同，跳过","Same comparison result; skip"),"Source and target differ"=>L("两端不同，按执行时确认的策略处理","Different; use the policy confirmed before running"),"Excluded by synchronization options"=>L("按同步规则排除","Excluded by synchronization options"),"Excluded target retained"=>L("排除的目标保留","Excluded target retained"),"Target only; permanently delete"=>L("目标独有，将永久删除","Target only; permanently delete"),_=>L("目标独有，保留","Target only; retained")};
    async Task Execute()
    {
        if(plan is not {ChangeCount:>0} captured||submitting)return;submitting=true;UpdateButtons();
        try
        {
            var policy=new ComboBox{Header=L("变化文件处理","Changed files"),ItemsSource=new[]{L("替换目标文件","Replace target files"),L("跳过变化文件","Skip changed files"),L("保留两份","Keep both")},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};
            var form=new StackPanel{Spacing=10};form.Children.Add(new TextBlock{Text=session.FileEndpointLabel+"\n"+(captured.Upload?L("本机 → 远端","Local → Remote"):L("远端 → 本机","Remote → Local"))+"\n"+SFTPEntry.DisplayText(local!)+"\n"+SFTPEntry.DisplayText(remote)+global::Ion.Platform.UILanguage.F($"\n共 {captured.ChangeCount} 项变更；永久删除 {captured.DeletionCount} 项。取消不会撤销已完成修改。",$"\n{captured.ChangeCount} changes; {captured.DeletionCount} permanent deletions. Cancellation does not undo completed changes."),TextWrapping=TextWrapping.Wrap});form.Children.Add(policy);
            var dialog=SFTPWorkflowUI.Dialog(surface.XamlRoot,surface.RequestedTheme,L("执行单向同步？","Run one-way synchronization?"),form,L("继续","Continue"));
            DialogObserver?.Invoke(dialog);if(await SFTPWorkflowUI.Show(dialog,lifetime.Token)!=ContentDialogResult.Primary)return;
            if(captured.DeletionCount>0)
            {
                var typed=new TextBox{Header=L("输入 DELETE 确认永久删除","Type DELETE to confirm permanent deletion")};var warning=new StackPanel{Spacing=10};warning.Children.Add(new TextBlock{Text=global::Ion.Platform.UILanguage.F($"目标：{SFTPEntry.DisplayText(captured.Upload?remote:local!)}\n永久删除 {captured.DeletionCount} 项。请先核对预览中的删除项。",$"Target: {SFTPEntry.DisplayText(captured.Upload?remote:local!)}\nPermanently delete {captured.DeletionCount} items. Review Delete items in the preview first."),TextWrapping=TextWrapping.Wrap});warning.Children.Add(typed);
                var confirmation=SFTPWorkflowUI.Dialog(surface.XamlRoot,surface.RequestedTheme,L("确认永久删除","Confirm permanent deletions"),warning,L("删除并同步","Delete and synchronize"));confirmation.IsPrimaryButtonEnabled=false;typed.TextChanged+=(_,_)=>confirmation.IsPrimaryButtonEnabled=typed.Text=="DELETE";DialogObserver?.Invoke(confirmation);if(await SFTPWorkflowUI.Show(confirmation,lifetime.Token)!=ContentDialogResult.Primary||typed.Text!="DELETE")return;
            }
            if(!session.Running||!ReferenceEquals(plan,captured))throw new IOException(L("预览已失效，请重新扫描。","Preview is no longer valid; scan again."));
            var choice=policy.SelectedIndex switch{1=>SFTPConflictChoice.Skip,2=>SFTPConflictChoice.KeepBoth,_=>SFTPConflictChoice.Replace};
            var work=queue.EnqueueSyncAsync(captured,choice,L("文件夹同步","Folder synchronization"),deletionConfirmed:captured.DeletionCount>0);Invalidate();notice.Text=L("已加入传输队列；关闭本窗口后继续。在传输批次中查看结果。","Queued; continues after this window closes. Check Transfers for results.");openTransfers();_ = Observe(work);
        }
        catch(Exception ex){if(!closed)notice.Text=L("同步未启动：","Synchronization did not start: ")+ex.Message;}
        finally{submitting=false;UpdateButtons();}
    }
    async Task Observe(Task<SFTPBatchResult> work){try{await work;}catch(Exception ex){if(!closed)notice.Text=L("同步停止：","Synchronization stopped: ")+ex.Message;}}
    async Task Compare()
    {
        if(plan==null||list.SelectedItem is not SFTPSyncPreviewRow row)return;
        try
        {
            var result=await session.PreviewSyncTextAsync(plan,row.Item.RelativePath,lifetime.Token);
            if(closed)return;var previewWindow=new Window{Title=L("同步内容比较","Synchronization comparison")};
            var paths=plan.PathsFor(row.Item.RelativePath);var panel=new SFTPSyncComparisonView(result,paths.Local,paths.Remote,plan.Upload,highlighter);
            var previewSurface=new Grid();var previewChrome=new SFTPTransferWindowChrome(previewWindow,window,previewSurface,panel,L("同步内容比较（只读快照）","Synchronization comparison (read-only snapshot)"),1100,740,680,520);if(themeSource!=null&&themeBrushes!=null)previewChrome.ApplyTheme(themeSource,themeBrushes);previewChrome.Place();previewChrome.BeforeShow();previewWindow.Closed+=(_,_)=>{comparisons.Remove(previewWindow);previewChrome.Dispose();};comparisons.Add(previewWindow,previewChrome);AccessibleUI.Prepare(previewSurface);previewWindow.Activate();
        }
        catch(Exception ex){if(!closed)notice.Text=L("无法比较内容：","Cannot compare contents: ")+ex.Message;}
    }
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes){themeSource=source;themeBrushes=brushes;chrome.ApplyTheme(source,brushes);foreach(var comparison in comparisons.Values)comparison.ApplyTheme(source,brushes);}
    internal void Show(){chrome.Place();chrome.BeforeShow();window.Activate();}
    internal void Close(){if(!closed)window.Close();}
}
