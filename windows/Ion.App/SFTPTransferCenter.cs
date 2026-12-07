using System.Collections.ObjectModel;
using System.ComponentModel;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;

namespace Ion.App;

sealed class SFTPBatchDisclosure(Action action):System.Windows.Input.ICommand
{
    public event EventHandler? CanExecuteChanged {add{} remove{}}
    public bool CanExecute(object? value)=>true;
    public void Execute(object? value)=>action();
}
public sealed class SFTPTaskRow : INotifyPropertyChanged
{
    public Guid Id {get;init;}
    public bool Batch {get;init;}
    public System.Windows.Input.ICommand? Toggle {get;init;}
    public Visibility DisclosureVisibility=>Batch?Visibility.Visible:Visibility.Collapsed;
    bool expanded;public bool Expanded {get=>expanded;set{if(expanded!=value){expanded=value;PropertyChanged?.Invoke(this,new(nameof(Disclosure)));}}}
    public string Disclosure=>Expanded?"▾":"▸";
    double progress;public double Progress {get=>progress;set{if(progress!=value){progress=value;PropertyChanged?.Invoke(this,new(nameof(Progress)));}}}
    Visibility progressVisibility=Visibility.Collapsed;public Visibility ProgressVisibility {get=>progressVisibility;set{if(progressVisibility!=value){progressVisibility=value;PropertyChanged?.Invoke(this,new(nameof(ProgressVisibility)));}}}
    string title="",detail="",state="",alert="",fullDetails="",metrics="";
    public string Title {get=>title;set=>Set(ref title,value,nameof(Title));}
    public string Detail {get=>detail;set=>Set(ref detail,value,nameof(Detail));}
    public string State {get=>state;set=>Set(ref state,value,nameof(State));}
    public string Alert {get=>alert;set{Set(ref alert,value,nameof(Alert));PropertyChanged?.Invoke(this,new(nameof(AlertVisibility)));}}
    public Visibility AlertVisibility=>string.IsNullOrWhiteSpace(Alert)?Visibility.Collapsed:Visibility.Visible;
    public Thickness Indent {get;init;}
    public string FullDetails {get=>fullDetails;set=>Set(ref fullDetails,value,nameof(FullDetails));}
    public string Metrics {get=>metrics;set=>Set(ref metrics,value,nameof(Metrics));}
    public string DetailsLabel=>Batch?L("位置与详情","Locations and details"):L("文件详情","File details");
    public string FilesLabel=>L("文件","Files");
    public string CopyLabel=>L("复制详情","Copy details");
    public string CancelLabel=>Batch?L("取消批次","Cancel batch"):L("取消文件","Cancel file");
    public string CancelHelp=>L("取消保留已完成文件；取消批次中的文件也会停止该批次的剩余文件。","Cancel keeps completed files; cancelling a file in a batch also stops the remaining files in that batch.");
    public System.Windows.Input.ICommand? Copy {get;init;}
    public System.Windows.Input.ICommand? Cancel {get;init;}
    Visibility cancelVisibility=Visibility.Collapsed;
    public Visibility CancelVisibility {get=>cancelVisibility;set{if(cancelVisibility!=value){cancelVisibility=value;PropertyChanged?.Invoke(this,new(nameof(CancelVisibility)));}}}
    bool indeterminate;
    public bool Indeterminate {get=>indeterminate;set{if(indeterminate!=value){indeterminate=value;PropertyChanged?.Invoke(this,new(nameof(Indeterminate)));}}}
    void Set(ref string field,string value,string name){if(field!=value){field=value;PropertyChanged?.Invoke(this,new(name));}}
    public event PropertyChangedEventHandler? PropertyChanged;
}
sealed class SFTPTransferCenter
{
    readonly SFTPTaskRegistry registry;
    readonly string journals;
    readonly Action<bool>? modalState;
    CancellationTokenSource? workflow;
    readonly Button resolve=new(){Content=L("处理冲突…","Resolve conflicts…"),Visibility=Visibility.Collapsed};
    readonly Button recover=new(){Content=L("恢复未完成传输…","Recover unfinished transfers…")};
    readonly Window window=new(){Title=L("Ion · 传输任务","Ion · Transfer tasks")};
    readonly Grid surface=new();
    readonly Grid root=new(){Padding=new Thickness(20,12,20,16),RowSpacing=10};
    readonly SFTPTransferWindowChrome chrome;
    readonly ComboBox connections=new(){PlaceholderText=L("连接范围","Connection scope"),MinWidth=220,MaxWidth=400};
    readonly ComboBox filter=new(){ItemsSource=new[]{L("全部","All"),L("进行中","Active"),L("失败","Failed"),L("需处理","Needs attention")},SelectedIndex=0,MinWidth=130};
    readonly TextBlock summary=new(){TextWrapping=TextWrapping.Wrap};
    readonly TextBlock notice=new(){TextWrapping=TextWrapping.Wrap,Visibility=Visibility.Collapsed};
    void Report(string text){notice.Text=text;notice.Visibility=string.IsNullOrWhiteSpace(text)?Visibility.Collapsed:Visibility.Visible;}
    readonly ListView list=new(){SelectionMode=ListViewSelectionMode.Multiple,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly ObservableCollection<SFTPTaskRow> rows=[];
    readonly HashSet<Guid> expanded=[];

    readonly Button cancel=new(){Content=L("取消所选","Cancel selected"),IsEnabled=false};
    readonly Button clear=new(){Content=L("清除已结束","Clear finished")};
    readonly DispatcherTimer timer=new(){Interval=TimeSpan.FromMilliseconds(500)};
    readonly TextBlock empty=new(){Text=L("此范围内暂无任务。传输会在隐藏窗口后继续。","No tasks in this scope. Transfers continue while this window is hidden."),TextWrapping=TextWrapping.Wrap,Margin=new Thickness(12)};
    SFTPRegistrySnapshot snapshot=new([],[],[],0);
    Guid? scope;
    bool changing,permanent,shown;
    string connectionKey="\0";
    sealed record Scope(Guid? Id,string Label){public override string ToString()=>Label;}
    internal SFTPTransferCenter(SFTPTaskRegistry registry,string journals,Window owner,Action<bool>? modalState=null)
    {
        this.registry=registry;this.journals=journals;this.modalState=modalState;chrome=new(window,owner,surface,root);
        foreach(var height in new[]{GridLength.Auto,GridLength.Auto,GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto})root.RowDefinitions.Add(new(){Height=height});
        var tools=new FlowPanel{Spacing=10};tools.Children.Add(connections);tools.Children.Add(filter);root.Children.Add(tools);
        var summaryRow=new Grid{ColumnSpacing=12};summaryRow.ColumnDefinitions.Add(new());summaryRow.ColumnDefinitions.Add(new(){Width=GridLength.Auto});summaryRow.Children.Add(summary);
        var actions=new FlowPanel{Spacing=8};actions.Children.Add(cancel);actions.Children.Add(clear);Grid.SetColumn(actions,1);summaryRow.Children.Add(actions);Grid.SetRow(summaryRow,1);root.Children.Add(summaryRow);
        var feedback=new StackPanel{Spacing=6};feedback.Children.Add(new TextBlock{Text=L("取消会保留已完成的文件；关闭此窗口后，传输仍会继续。","Cancel keeps completed files. Transfers continue when this window closes."),TextWrapping=TextWrapping.Wrap,Opacity=.7,FontSize=12});feedback.Children.Add(resolve);feedback.Children.Add(notice);Grid.SetRow(feedback,2);root.Children.Add(feedback);
        list.ItemsSource=rows;
        list.ItemTemplate=(DataTemplate)XamlReader.Load("""
        <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <Grid Padding="4,12" RowSpacing="6" Margin="{Binding Indent}" BorderThickness="0,0,0,1" BorderBrush="{ThemeResource DividerStrokeColorDefaultBrush}">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <Grid ColumnSpacing="12"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/><TextBlock Grid.Column="1" Text="{Binding State}" FontSize="12" VerticalAlignment="Center"/>
            </Grid>
            <TextBlock Grid.Row="1" Text="{Binding Detail}" TextTrimming="CharacterEllipsis" FontSize="12" Opacity="0.75"/>
            <StackPanel Grid.Row="2" Spacing="4"><ProgressBar Value="{Binding Progress}" IsIndeterminate="{Binding Indeterminate}" Minimum="0" Maximum="100" Visibility="{Binding ProgressVisibility}"/><TextBlock Text="{Binding Metrics}" FontSize="12" Opacity="0.75" TextWrapping="Wrap"/></StackPanel>
            <Expander Grid.Row="3" Header="{Binding DetailsLabel}" HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch">
              <StackPanel Spacing="8"><TextBlock Text="{Binding FullDetails}" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontSize="12"/><Button Content="{Binding CopyLabel}" Command="{Binding Copy}"/></StackPanel>
            </Expander>
            <TextBlock Grid.Row="4" Text="{Binding Alert}" Visibility="{Binding AlertVisibility}" TextWrapping="Wrap" MaxLines="3" FontSize="12"/>
            <StackPanel Grid.Row="5" Orientation="Horizontal" Spacing="6" Visibility="{Binding DisclosureVisibility}"><Button Content="{Binding Disclosure}" Command="{Binding Toggle}" AutomationProperties.Name="Expand or collapse batch" Padding="6"/><TextBlock Text="{Binding FilesLabel}" VerticalAlignment="Center" FontSize="12"/></StackPanel>
            <Button Grid.Row="6" Content="{Binding CancelLabel}" Command="{Binding Cancel}" ToolTipService.ToolTip="{Binding CancelHelp}" Visibility="{Binding CancelVisibility}" HorizontalAlignment="Left"/>
          </Grid>
        </DataTemplate>
        """);
        var body=new Grid();body.Children.Add(list);body.Children.Add(empty);Grid.SetRow(body,3);root.Children.Add(body);
        var footer=new FlowPanel{Spacing=10};footer.Children.Add(recover);var hide=new Button{Content=L("关闭窗口","Close window")};footer.Children.Add(hide);Grid.SetRow(footer,4);root.Children.Add(footer);
        root.SizeChanged+=(_,_)=>{bool compact=root.ActualWidth<720;Grid.SetColumn(actions,compact?0:1);Grid.SetRow(actions,compact?1:0);if(summaryRow.RowDefinitions.Count==0){summaryRow.RowDefinitions.Add(new(){Height=GridLength.Auto});summaryRow.RowDefinitions.Add(new(){Height=GridLength.Auto});}summaryRow.RowSpacing=compact?8:0;};
        connections.SelectionChanged+=(_,_)=>{if(!changing){scope=(connections.SelectedItem as Scope)?.Id;Report("");Refresh();}};
        filter.SelectionChanged+=(_,_)=>{if(!changing)Refresh();};list.SelectionChanged+=(_,_)=>RefreshDetails();
        cancel.Click+=(_,_)=>{foreach(var row in list.SelectedItems.OfType<SFTPTaskRow>().ToArray())CancelRow(row.Id,row.Batch);Refresh();};
        clear.Click+=(_,_)=>{registry.ClearCompleted(scope);Report("");Refresh();};hide.Click+=(_,_)=>Hide();
        ToolTipService.SetToolTip(cancel,L("取消文件会停止其所属批次的剩余文件；其他批次不受影响。","Cancelling a file stops the remaining files in its batch; other batches continue."));
        ToolTipService.SetToolTip(clear,L("仅清理本范围的内存显示；保留需处理项，不删除文件、临时片段或恢复记录。","Removes in-memory display records in this scope, retaining attention items. Files, fragments and recovery journals are untouched."));
        resolve.Click+=async(_,_)=>await ResolveConflict();
        recover.Click+=async(_,_)=>
        {
            if(workflow!=null)return;
            Guid? connection=scope;if(list.SelectedItem is SFTPTaskRow row)connection=row.Batch?snapshot.Batches.FirstOrDefault(b=>b.Batch.Id==row.Id)?.ConnectionId:snapshot.Tasks.FirstOrDefault(t=>t.Id==row.Id)?.ConnectionId;
            var session=connection==null?null:registry.FindSession(connection.Value);
            if(session is not {Running:true}||!session.Ready.IsCompletedSuccessfully){Report(L("请先重新连接同一主机，再选择该连接恢复；历史记录不会自动重连。","Reconnect the same host, then select that connection for recovery. History never reconnects automatically."));return;}
            workflow=new CancellationTokenSource();modalState?.Invoke(true);recover.IsEnabled=false;
            try{await SFTPWorkflowUI.Recover(root.XamlRoot,root.RequestedTheme,session,registry.GetQueue(session,journals),journals,workflow.Token,text=>{if(shown&&(scope==null||scope==connection))Report(session.FileEndpointLabel+"\n"+text);});}
            catch(OperationCanceledException){}catch(Exception ex){Report(L("恢复未提交：","Recovery not submitted: ")+ex.Message);}
            finally{workflow.Dispose();workflow=null;modalState?.Invoke(false);recover.IsEnabled=true;Refresh();}
        };
        window.AppWindow.Closing+=(_,e)=>{if(!permanent){e.Cancel=true;Hide();}};window.Closed+=(_,_)=>{timer.Stop();chrome.Dispose();};timer.Tick+=(_,_)=>Refresh();
        AccessibleUI.Prepare(root);AccessibleUI.Status(summary,L("传输任务摘要","Transfer task summary"));AccessibleUI.Status(notice,L("传输操作反馈","Transfer action feedback"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(list,L("传输任务列表","Transfer tasks"));
    }
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes)
    {
        root.RequestedTheme=source.RequestedTheme;root.Language=source.Language;
        foreach(var pair in brushes)root.Resources[pair.Key]=pair.Value;
        chrome.ApplyTheme(source,brushes);
    }
    internal void Show(Guid? connection)
    {if(scope!=connection)workflow?.Cancel();scope=connection;connectionKey="\0";Refresh();shown=true;chrome.Place();chrome.BeforeShow();window.Activate();timer.Start();}
    internal void Hide(){workflow?.Cancel();shown=false;timer.Stop();window.AppWindow.Hide();}
    internal void ClosePermanently(){if(permanent)return;permanent=true;workflow?.Cancel();shown=false;timer.Stop();window.Close();}
    internal bool HasRenderedRows()
    {
        static bool Find(DependencyObject node){if(node is TextBlock text&&text.Text.Contains("PUBLIC"))return true;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)if(Find(VisualTreeHelper.GetChild(node,i)))return true;return false;}
        return Find(list);
    }
    internal bool Visible=>shown;
    internal Guid? ScopeId=>scope;
    internal int RowCount=>rows.Count;
    internal Window NativeWindow=>window;
    internal int CaptionHoverResetCount=>chrome.HoverResetCount;
    internal void Refresh()
    {
        if(changing)return;changing=true;
        try
        {
            snapshot=registry.Snapshot();expanded.IntersectWith(snapshot.Batches.Select(b=>b.Batch.Id));int waiting=registry.Conflicts(scope).Length;resolve.Visibility=waiting>0?Visibility.Visible:Visibility.Collapsed;resolve.Content=global::Ion.Platform.UILanguage.F($"处理冲突 ({waiting})…",$"Resolve conflicts ({waiting})…");
            string key=string.Join("|",snapshot.Connections.Select(c=>c.Id+":"+c.Connected));
            if(key!=connectionKey)
            {
                connectionKey=key;var options=new List<Scope>{new(null,L("全部连接","All connections"))};options.AddRange(snapshot.Connections.Select(c=>new Scope(c.Id,c.Label+(c.Connected?"":L(" · 已结束连接"," · Ended connection")))));
                // A pinned ended scope remains explicit even after its history is cleared.
                if(scope!=null&&!options.Any(o=>o.Id==scope))options.Add(new(scope,L("已结束连接（记录已清除）","Ended connection (records cleared)")));
                connections.ItemsSource=options;connections.SelectedItem=options.Single(o=>o.Id==scope);
            }
            var names=snapshot.Connections.ToDictionary(c=>c.Id,c=>c.Label+(c.Connected?"":L(" · 已结束"," · Ended")));
            bool Include(string phase,bool active,bool attention)=>filter.SelectedIndex switch{1=>active,2=>phase=="Failed",3=>attention,_=>true};
            var desired=new List<(Guid Id,bool Batch,string Title,string Detail)>();
            foreach(var batch in snapshot.Batches.Where(b=>scope==null||b.ConnectionId==scope))
            {
                var b=batch.Batch;
                if(Include(b.Phase,batch.Active,b.Phase is "Failed" or "WaitingForDecision"||snapshot.Tasks.Any(t=>t.BatchId==b.Id&&t.NeedsAttention))||snapshot.Tasks.Any(t=>t.BatchId==b.Id&&Include(t.Progress.Phase,t.Active,t.NeedsAttention)))desired.Add((b.Id,true,(b.Upload?L("上传 · ","Upload · "):L("下载 · ","Download · "))+names.GetValueOrDefault(batch.ConnectionId,""),L("目标：","To: ")+(string.IsNullOrEmpty(b.Destinations)?L("正在准备位置…","Preparing locations…"):b.Destinations)));
                if(expanded.Contains(b.Id))foreach(var task in snapshot.Tasks.Where(t=>t.BatchId==b.Id&&(scope==null||t.ConnectionId==scope)))AddTask(task,"    ");
            }
            foreach(var task in snapshot.Tasks.Where(t=>(t.BatchId==null||!snapshot.Batches.Any(b=>b.Batch.Id==t.BatchId))&&(scope==null||t.ConnectionId==scope)))AddTask(task,"");
            void AddTask(SFTPTaskSnapshot task,string indent)
            {
                var p=task.Progress;if(!Include(p.Phase,task.Active,task.NeedsAttention))return;
                desired.Add((task.Id,false,indent+(task.Upload?L("上传 · ","Upload · "):L("下载 · ","Download · "))+SFTPEntry.DisplayText(task.Upload?Path.GetFileName(task.LocalPath):task.RemotePath.Split('/').Last()),L("目标：","To: ")+SFTPEntry.DisplayText(task.Upload?task.RemotePath:task.LocalPath)));
            }
            var ids=desired.Select(d=>d.Id).ToHashSet();for(int i=rows.Count-1;i>=0;i--)if(!ids.Contains(rows[i].Id))rows.RemoveAt(i);
            for(int i=0;i<desired.Count;i++){var d=desired[i];var row=rows.FirstOrDefault(r=>r.Id==d.Id);if(row==null){row=new(){Id=d.Id,Batch=d.Batch,Indent=new Thickness(!d.Batch&&snapshot.Tasks.First(t=>t.Id==d.Id).BatchId!=null?24:0,0,0,0),Toggle=new SFTPBatchDisclosure(()=>{if(!expanded.Add(d.Id))expanded.Remove(d.Id);Refresh();}),Copy=new SFTPBatchDisclosure(()=>CopyDetails(d.Id,d.Batch)),Cancel=new SFTPBatchDisclosure(()=>{CancelRow(d.Id,d.Batch);Refresh();})};rows.Insert(i,row);}else if(rows.IndexOf(row)!=i)rows.Move(rows.IndexOf(row),i);row.Title=d.Title;row.Detail=d.Detail;row.Expanded=expanded.Contains(d.Id);
                var taskProgress=snapshot.Tasks.FirstOrDefault(t=>t.Id==d.Id);var batchProgress=snapshot.Batches.FirstOrDefault(b=>b.Batch.Id==d.Id);
                row.State=Phase(taskProgress!=null?taskProgress.Cancelling&&taskProgress.Active?"Cancelling":taskProgress.Progress.Phase:batchProgress!.Cancelling&&batchProgress.Active?"Cancelling":batchProgress.Batch.Phase);
                row.FullDetails=Details(d.Id,d.Batch);row.Alert=taskProgress?.Progress.Error??batchProgress?.Batch.Error??"";
                bool active=taskProgress?.Active??batchProgress?.Active??false;
                row.CancelVisibility=active&&!(taskProgress?.Cancelling??batchProgress?.Cancelling??false)?Visibility.Visible:Visibility.Collapsed;
                var children=snapshot.Tasks.Where(t=>t.BatchId==d.Id).ToArray();
                bool known=taskProgress?.Progress.Total>0||batchProgress?.Batch is {Total:>0,TotalBytes:>0} batchSize&&children.Length==batchSize.Total&&children.All(t=>t.Progress.Total>0);
                long bytes=taskProgress?.Progress.Bytes??children.Sum(t=>t.Progress.Bytes),total=taskProgress?.Progress.Total??batchProgress?.Batch.TotalBytes??0;
                row.ProgressVisibility=active?Visibility.Visible:Visibility.Collapsed;row.Indeterminate=active&&!known;row.Progress=known?Math.Clamp(bytes*100d/total,0,100):0;
                row.Metrics=taskProgress!=null?Size(bytes)+(total>0?" / "+Size(total):""):global::Ion.Platform.UILanguage.F($"完成 {batchProgress!.Batch.Completed} / {batchProgress.Batch.Total} · 跳过 {batchProgress.Batch.Skipped}",$"{batchProgress!.Batch.Completed} / {batchProgress.Batch.Total} completed · {batchProgress.Batch.Skipped} skipped")+(known?" · "+Size(bytes)+" / "+Size(total):active?L(" · 总体字节进度待确定"," · Overall byte progress not yet known"):"");
            }
            empty.Visibility=rows.Count==0?Visibility.Visible:Visibility.Collapsed;
            var selectedTasks=snapshot.Tasks.Where(t=>scope==null||t.ConnectionId==scope).ToArray();
            summary.Text=global::Ion.Platform.UILanguage.F($"{selectedTasks.Count(t=>t.Active)} 项进行中 · {selectedTasks.Count(t=>t.NeedsAttention)} 项需处理 · {selectedTasks.Count(t=>t.Progress.Phase=="Completed")} 项已完成",$"{selectedTasks.Count(t=>t.Active)} active · {selectedTasks.Count(t=>t.NeedsAttention)} need attention · {selectedTasks.Count(t=>t.Progress.Phase=="Completed")} completed")+(snapshot.Evicted>0?global::Ion.Platform.UILanguage.F($"\n历史已达上限，较早摘要已移除 {snapshot.Evicted} 项；文件及磁盘恢复记录保留。",$"\nHistory limit reached: {snapshot.Evicted} older summaries removed; files and on-disk journals retained."):"");
            RefreshDetails();
        }
        finally{changing=false;}
    }
    string Details(Guid id,bool batch)
    {
        string text="";
        {
            if(batch&&snapshot.Batches.FirstOrDefault(b=>b.Batch.Id==id) is {} b)
            {text=b.Batch.Label+"\n"+snapshot.Connections.FirstOrDefault(c=>c.Id==b.ConnectionId)?.Label+"\n"+Phase(b.Cancelling&&b.Active?"Cancelling":b.Batch.Phase)+global::Ion.Platform.UILanguage.F($"\n文件 {b.Batch.Total}，完成 {b.Batch.Completed}，跳过 {b.Batch.Skipped}",$"\n{b.Batch.Total} files, {b.Batch.Completed} completed, {b.Batch.Skipped} skipped")+"\n"+b.Batch.Paths+"\n"+b.Batch.Error;}
            else if(snapshot.Tasks.FirstOrDefault(t=>t.Id==id) is {} task)
            {
                var p=task.Progress;text=L("任务：","Task: ")+task.Id+"\n"+snapshot.Connections.FirstOrDefault(c=>c.Id==task.ConnectionId)?.Label+"\n"+Phase(task.Cancelling&&task.Active?"Cancelling":p.Phase)+"\n"+L("本机：","Local: ")+SFTPEntry.DisplayText(task.LocalPath)+"\n"+L("远端：","Remote: ")+SFTPEntry.DisplayText(task.RemotePath)+$"\n{p.Bytes:N0} / {p.Total:N0} B\n"+p.Error+(p.JournalPath==null?"":"\n"+L("恢复记录：","Recovery journal: ")+p.JournalPath)+(p.TemporaryPath==null?"":"\n"+L("临时片段：","Temporary fragment: ")+SFTPEntry.DisplayText(p.TemporaryPath))+"\n"+L("失败不代表可以直接恢复。恢复须重新验证端点、主机密钥、源文件与片段；结果待核验时先检查目标，不能自动重传。","Failure does not guarantee resumability. Recovery rechecks endpoint, host key, source and fragment; inspect uncertain outcomes before any retry.");
            }
        }
        return text.Trim();
    }
    void RefreshDetails()
    {
        cancel.IsEnabled=list.SelectedItems.OfType<SFTPTaskRow>().Any(r=>r.CancelVisibility==Visibility.Visible);
        clear.IsEnabled=snapshot.Tasks.Any(t=>(scope==null||t.ConnectionId==scope)&&!t.Active&&!t.NeedsAttention)||snapshot.Batches.Any(b=>(scope==null||b.ConnectionId==scope)&&!b.Active&&(b.Batch.Phase is "Completed" or "Cancelled")&&!snapshot.Tasks.Any(t=>t.BatchId==b.Batch.Id&&t.NeedsAttention));
    }
    void CancelRow(Guid id,bool batch){if(batch)registry.CancelBatch(id);else registry.CancelTask(id);}
    void CopyDetails(Guid id,bool batch)
    {try{var data=new DataPackage();data.SetText(Details(id,batch));Clipboard.SetContent(data);}catch{Report(L("复制失败，可在展开详情中选择文字复制。","Copy failed; select text in expanded details to copy."));}}
    static string Size(long bytes)=>bytes>=1024L*1024*1024?$"{bytes/(1024d*1024*1024):0.0} GiB":bytes>=1024*1024?$"{bytes/(1024d*1024):0.0} MiB":bytes>=1024?$"{bytes/1024d:0.0} KiB":$"{bytes} B";
    internal Action<ContentDialog?>? ConflictDialogObserver;
    internal async Task ResolveConflict()
    {
        if(workflow!=null)return;var pending=registry.Conflicts(scope).FirstOrDefault();if(pending.Conflict==null)return;
        workflow=new();modalState?.Invoke(true);
        try
        {
            var answer=await SFTPConflictUI.Review(root.XamlRoot,root.RequestedTheme,pending.Label,pending.Conflict,workflow.Token,ConflictDialogObserver);
            if(answer!=null)Report(registry.ResolveConflict(pending.ConnectionId,pending.Conflict.Id,answer)?L("已应用冲突选择。","Conflict decision applied."):L("此冲突已结束，请刷新查看。","Conflict already ended; refresh the task list."));
        }
        catch(OperationCanceledException){}catch(Exception ex){Report(ex.Message);}finally{workflow.Dispose();workflow=null;modalState?.Invoke(false);Refresh();}
    }
    internal static string Phase(string phase)=>phase switch
    {
        "WaitingForDecision"=>L("等待冲突确认","Waiting for conflict decision"),"Queued"=>L("排队","Queued"),"Preparing" or "Connecting" or "HashingSource"=>L("准备中","Preparing"),"Transferring"=>L("传输中","Transferring"),"Verifying" or "CheckingPartial"=>L("校验中","Verifying"),"Committing" or "CommitPending"=>L("提交中","Committing"),"Completed"=>L("已完成","Completed"),"Cancelled"=>L("已取消","Cancelled"),"Cancelling"=>L("正在取消","Cancelling"),"Failed"=>L("失败","Failed"),"OutcomeUnknown"=>L("结果待核验","Outcome unknown"),_=>phase
    };
}
public partial class App
{
    SFTPTransferCenter? transferCenter;
    void ShowTransfers(SSHSession? session=null)
    {
        transferCenter??=new(transferRegistry,paths.Data,window,FileDialogState);transferCenter.ApplyTheme(root,chromeBrushes);transferCenter.Show(session==null?null:transferRegistry.ConnectionId(session));
    }
}
