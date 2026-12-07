using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    // Synthetic view regression, only invoked by explicit fresh-data UX1a acceptance.
    internal async Task<int> CheckBrowserView()
    {
        int checks=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;}
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {if(node is T match)yield return match;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var item in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return item;}
        async Task Wait(Func<bool> condition){var until=DateTime.UtcNow.AddSeconds(8);while(!condition()&&DateTime.UtcNow<until)await Task.Delay(50);}
        static SFTPEntry File(string name)=>new(name,1536,null,0x8000);
        var listing=new SFTPDirectory("/synthetic",[new("folder",null,null,0x4000),File("report.txt"),File("中文 文件.txt"),File(".hidden"),File("line\nname")]);
        void Commit(SFTPDirectory value){resolved=value.Path;browserState.Commit(value);filter.Text=browserState.Filter;path.Text=value.Path;RefreshVisibleEntries();}
        Commit(listing);await Task.Delay(600);entries.UpdateLayout();
        Check(entries.Items.Count==5&&entries.SelectionMode==ListViewSelectionMode.Extended,"native extended list bound");
        entries.ScrollIntoView(entries.Items.OfType<SFTPBrowserRow>().Single(r=>r.Entry.Name=="中文 文件.txt"));await Wait(()=>Find<TextBlock>(entries).Any(t=>t.Text=="中文 文件.txt"));
        Check(Find<TextBlock>(entries).Any(t=>t.Text=="中文 文件.txt"),"runtime template renders Unicode file name: "+string.Join("|",Find<TextBlock>(entries).Select(t=>t.Text)));
        Check(Find<TextBlock>(entries).Any(t=>t.Text=="1.5 KiB"),"runtime template renders formatted file size");
        entries.ScrollIntoView(entries.Items.OfType<SFTPBrowserRow>().Single(r=>r.Entry.Name=="line\nname"));await Wait(()=>Find<TextBlock>(entries).Any(t=>t.Text=="line\\u{A}name"));
        Check(Find<TextBlock>(entries).Any(t=>t.Text=="line\\u{A}name"),"runtime template escapes remote control characters");
        entries.SelectedItems.Add(entries.Items.OfType<SFTPBrowserRow>().Single(r=>r.Entry.Name==".hidden"));
        Check(browserState.Selected is [{Name:".hidden"}]&&pickDownload.IsEnabled,"native selection event updates model and download action");
        browserState.ShowHidden=false;RefreshVisibleEntries();
        Check(entries.SelectedItems.Count==0&&browserState.Selected.Length==1&&selectionInfo.Text.Contains("1 hidden"),"hidden selection retained and visibly counted");
        filter.Text="txt";await Wait(()=>browserState.Filter=="txt");entries.SelectedItems.Add(entries.Items.OfType<SFTPBrowserRow>().Single(r=>r.Entry.Name=="report.txt"));
        Check(browserState.Selected.Length==2&&pickDownload.IsEnabled,"visible selection event preserves hidden item and enables complete multi-download");
        browserState.SelectAllVisible();RestoreVisibleSelection();Check(entries.SelectedItems.Count==2&&browserState.Selected.Length==3,"select visible retains hidden item: native="+entries.SelectedItems.Count+", model="+browserState.Selected.Length+", filter="+filter.Text);
        Commit(listing);Check(filter.Text=="txt"&&browserState.Selected.Length==3,"same-directory refresh restores selected native rows");
        filter.Text="no-match";await Wait(()=>browserState.Filter=="no-match");Check(emptyFiles.Visibility==Visibility.Visible&&browserState.Selected.Length==3,"empty filter does not clear hidden selections");
        browserState.ClearSelection();RestoreVisibleSelection();Check(!clearSelection.IsEnabled&&browserState.Selected.Length==0,"clear selection resets native and hidden selection");
        Commit(new("/other",[File("report.txt")]));await Task.Delay(80);Check(filter.Text==""&&browserState.Selected.Length==0,"new directory resets filter and raw selection");
        Check(status.Visibility==Visibility.Collapsed,"empty status has zero layout occupancy");
        Commit(listing);browserState.ShowHidden=true;RefreshVisibleEntries();
        entries.SelectedItems.Add(entries.Items.OfType<SFTPBrowserRow>().Single(r=>r.Entry.Name=="report.txt"));
        Check(!Find<TabView>(Surface!).Any(),"file surface has no legacy advanced tab");
        Check(hiddenFiles.IsLoaded,"hidden-file switch is directly visible");
        browserState.SelectOnly("folder");RestoreVisibleSelection();Check(pickDownload.IsEnabled,"unified download includes directory selections");
        Check(entries.AllowDrop,"file surface accepts storage item drops");
        await ObservePickedBatch(Task.FromException<SFTPBatchResult>(new IOException("PUBLIC synthetic failure")));
        Check(status.Text.Contains("PUBLIC synthetic failure")&&batchStatus.Text==status.Text,"batch errors are visible in the compact panel as well as task details");status.Text="";
        return checks;
    }
    internal async Task<int> CheckFollowNavigationControls()
    {
        int count=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);count++;}
        async Task Wait(Func<bool> test){var until=DateTime.UtcNow.AddSeconds(20);while(!test()&&DateTime.UtcNow<until)await Task.Delay(30);if(!test())throw new Exception("Follow control timed out");}
        void Click(Button button)=>((Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider)new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer(button).GetPattern(Microsoft.UI.Xaml.Automation.Peers.PatternInterface.Invoke)).Invoke();
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        Check(!Find<Button>(Surface!).Any(b=>b.Content as string is "Copy setup command" or "Locate" or "复制启用命令" or "定位"),"setup and locate buttons do not occupy the file panel");
        if(!FollowsTerminalDirectory||resolved==null)throw new Exception("Expected active following");string before=resolved;
        if(!path.Focus(FocusState.Programmatic))throw new Exception("Path could not receive focus");await Wait(()=>path.FocusState!=FocusState.Unfocused);Check(FollowsTerminalDirectory,"focusing path preserves follow intent");
        path.Text=before+"/unsubmitted-draft";await Wait(()=>pathDraft);Check(FollowsTerminalDirectory&&pathDraft,"typing an unsubmitted draft does not disable follow");
        go.Focus(FocusState.Programmatic);await Wait(()=>!pathDraft);Check(path.Text==before&&FollowsTerminalDirectory,"leaving an unsubmitted draft restores committed path and follows");
        Click(go);await Wait(()=>!Listing);Check(FollowsTerminalDirectory&&resolved==before,"native refresh button preserves following");
        RefreshCurrentDirectory();await Wait(()=>!Listing);Check(FollowsTerminalDirectory&&resolved==before,"keyboard refresh path uses the same follow-preserving action");
        path.Focus(FocusState.Programmatic);path.Text=SFTPPath.Parent(before);Begin(path.Text);await Wait(()=>!Listing);Check(!FollowsTerminalDirectory,"submitted manual navigation pauses following");
        FollowsTerminalDirectory=true;await Wait(()=>!Listing&&resolved==before);Check(true,"explicit resume returns to latest terminal directory");return count;
    }
    internal UIElement SyntheticSurface()
    {panelVisible=true;attached=true;Surface=(UIElement)dialog.Content;dialog.Content=null;return Surface;}
}

public partial class App
{
    async Task SFTPBrowserAcceptance()
    {
        SFTPBrowserDialog? browser=null;SSHSession? session=null;
        try
        {
            await Task.Delay(600);UILanguage.Current="en-US";
            using var cancelled=new CancellationTokenSource();cancelled.Cancel();
            var host=new SSHHost{Connection=new(){Alias="synthetic",Hostname="127.0.0.1",Port=1,User="fixture"},Authentication="automatic"};
            session=new([host],(_,_)=>throw new Exception("Synthetic view must never authenticate"),(_,_)=>throw new Exception("Synthetic view must never prompt"),cancelled.Token);
            try{await session.Ready;}catch(OperationCanceledException){}catch(IOException){}
            browser=new(root.XamlRoot,root.RequestedTheme,session,paths.Data,WinRT.Interop.WindowNative.GetWindowHandle(window));
            var panel=new Grid{Padding=new Thickness(12),RowSpacing=8};panel.RowDefinitions.Add(new(){Height=GridLength.Auto});panel.RowDefinitions.Add(new());
            panel.Children.Add(new TextBlock{Text="SFTP · synthetic files (no connection)",TextWrapping=TextWrapping.Wrap});
            var surface=(FrameworkElement)browser.SyntheticSurface();Grid.SetRow(surface,1);panel.Children.Add(surface);
            var previewGrid=new Grid{ColumnSpacing=12};previewGrid.ColumnDefinitions.Add(new());previewGrid.ColumnDefinitions.Add(new(){Width=new GridLength(380)});
            previewGrid.Children.Add(new TextBlock{Text="Synthetic file browser preview · no SSH connection",TextWrapping=TextWrapping.Wrap,Margin=new Thickness(12)});Grid.SetColumn(panel,1);previewGrid.Children.Add(panel);
            shell.Page.Visibility=Visibility.Visible;shell.TerminalHost.Visibility=Visibility.Collapsed;shell.Heading.Text="UX1a · SFTP browser preview";shell.ContentHost.Content=previewGrid;
            int checks=await browser.CheckBrowserView();
            paths.Log("ux1a-acceptance",new{passed=true,checks});
            if(Environment.GetCommandLineArgs().Contains("--ux1a-preview")){window.Closed+=async(_,_)=>await browser.StopAsync();session.Dispose();await session.Completion;return;}
            await browser.StopAsync();session.Dispose();await session.Completion;closeApproved=true;window.Close();
        }
        catch(Exception ex)
        {
            paths.Log("ux1a-acceptance",new{passed=false,error=ex.ToString()});
            if(Environment.GetCommandLineArgs().Contains("--ux1a-preview"))return;
            if(browser!=null)await browser.StopAsync();session?.Dispose();if(session!=null)await session.Completion;closeApproved=true;window.Close();
        }
    }
}
