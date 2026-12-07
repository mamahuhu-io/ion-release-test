using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;
sealed partial class SFTPBrowserDialog
{
    internal async Task SelectSynchronizationThroughEntry(SFTPDirectory listing,string name)
    {
        resolved=listing.Path;browserState.Commit(listing);browserState.SelectOnly(name);
        await ChooseSyncDirection();
    }
}
public partial class App
{
    async Task CaptureSyncPreview(Window native,string name)
    {
        await Task.Delay(150);var bitmap=new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();await bitmap.RenderAsync((UIElement)native.Content);
        var buffer=await bitmap.GetPixelsAsync();var bytes=new byte[checked((int)buffer.Length)];using(var reader=Windows.Storage.Streams.DataReader.FromBuffer(buffer))reader.ReadBytes(bytes);
        var folder=await Windows.Storage.StorageFolder.GetFolderFromPathAsync(paths.Data);var file=await folder.CreateFileAsync(name,Windows.Storage.CreationCollisionOption.ReplaceExisting);using var stream=await file.OpenAsync(Windows.Storage.FileAccessMode.ReadWrite);
        var encoder=await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId,stream);encoder.SetPixelData(Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,(uint)bitmap.PixelWidth,(uint)bitmap.PixelHeight,96,96,bytes);await encoder.FlushAsync();
    }
    async Task DirectorySyncAcceptance()
    {
        SSHSession? session=null;SFTPDirectorySyncWindow? sync=null;int checks=0;
        void Check(bool ok,string text){if(!ok)throw new Exception(text);checks++;paths.Log("sync-ui-check",new{text});}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        static void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        try
        {
            await Task.Delay(500);UILanguage.Current="en-US";
            session=new([new SSHHost{Connection=new(){Alias="PUBLIC-sync-ui",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            string local=Path.Combine(paths.Data,"PUBLIC-source");Directory.CreateDirectory(local);File.WriteAllText(Path.Combine(local,"PUBLIC.txt"),"PUBLIC ORIGINAL");string remote="/uploads/sync-ui-"+Guid.NewGuid().ToString("N");await session.ExecuteBatchAsync(await session.PlanBatchAsync(true,[new(local,remote)]),SFTPConflictChoice.Stop,paths.Data);
            var queue=transferRegistry.GetQueue(session,paths.Data);string extra=Path.Combine(paths.Data,"PUBLIC-extra.txt");File.WriteAllText(extra,"PUBLIC EXTRA");var t=await session.TransferFileAsync(true,extra,remote+"/extra.txt",paths.Data);await t.Result;File.WriteAllText(Path.Combine(local,"PUBLIC.txt"),"PUBLIC UPDATED");
            var entryBrowser=new SFTPBrowserDialog(root.XamlRoot,root.RequestedTheme,session,paths.Data,WinRT.Interop.WindowNative.GetWindowHandle(window),queue,openSynchronization:target=>ShowDirectorySync(session,target));
            await entryBrowser.SelectSynchronizationThroughEntry(await session.ListDirectoryAsync("/uploads"),remote.Split('/').Last());
            Check(synchronizationWindows.ContainsKey((session,remote))&&!synchronizationWindows.ContainsKey((session,"/uploads")),"browser selection entry opens selected child root instead of parent");await entryBrowser.StopAsync();
            sync=synchronizationWindows[(session,remote)];var native=sync.NativeWindow;await Task.Delay(200);var tree=(DependencyObject)native.Content;
            Check(native.ExtendsContentIntoTitleBar&&Find<TitleBar>(tree).Count()==1,"synchronization uses unified custom title bar");
            var more=Find<Microsoft.UI.Xaml.Controls.Primitives.ToggleButton>(tree).Single(b=>b.Content as string is "More options ▸" or "更多选项 ▸");more.IsChecked=true;await Task.Delay(180);var topScroll=Find<ScrollViewer>(tree).Single(s=>s.Name=="SynchronizationControls");Check(topScroll.ScrollableHeight<1,"expanded compact options fit the default window without a vertical scrollbar");more.IsChecked=false;
            Check(!Find<ContentDialog>(tree).Any()&&Find<ListView>(tree).Count()==1,"independent window contains difference list without legacy review dialog");
            Check(Find<ComboBox>(tree).Single().Items.Count==2,"both sync directions available in the same window");
            var bounds=native.AppWindow;var work=Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(bounds.Id,Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;
            Check(bounds.Position.X>=work.X&&bounds.Position.Y>=work.Y&&bounds.Position.X+bounds.Size.Width<=work.X+work.Width&&bounds.Position.Y+bounds.Size.Height<=work.Y+work.Height,"initial bounds fit monitor work area");
            var original=settings;foreach(bool light in new[]{true,false}){var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});Check(((FrameworkElement)native.Content).RequestedTheme==(light?ElementTheme.Light:ElementTheme.Dark)&&native.AppWindow.TitleBar.ButtonBackgroundColor==TerminalView.Brush(theme.Background).Color,"sync theme and caption follow "+light);}ApplyAndSave(original);UILanguage.Current="en-US";
            sync.SetLocal(local);sync.Configure(true,new(ComparesContents:true,DeletesTargetOnly:true));await sync.Scan();Check(sync.Plan is {DeletionCount:1,ChangeCount:2},"preview shows update and mirror deletion");
            Check(sync.VisibleCount==2,"differences-only default hides existing directory");
            await sync.CompareFirst();Check(sync.ComparisonWindows.Count==1,"difference row opens a bounded read-only comparison window");var comparison=sync.ComparisonWindows.Single();Check(comparison.ExtendsContentIntoTitleBar&&Find<SFTPSyncComparisonView>((DependencyObject)comparison.Content).Count()==1,"comparison uses unified title bar and virtualized side-by-side text panes");Check(Find<TextBlock>((DependencyObject)comparison.Content).Count(t=>t.Text.Contains("SHA-256"))==2,"comparison shows SHA256 evidence for each side");Check(Find<TextBlock>((DependencyObject)comparison.Content).Any(t=>t.Text.Contains(local))&&Find<TextBlock>((DependencyObject)comparison.Content).Any(t=>t.Text.Contains(remote)),"comparison exposes both actual root paths");var view=Find<SFTPSyncComparisonView>((DependencyObject)comparison.Content).Single();
            var longText=string.Join("\n",Enumerable.Range(0,3000).Select(i=>$"LINE-{i:D4} "+new string('x',i==0?12000:40)))+"\nEND-OF-FILE";
            var stress=new SFTPSyncComparisonView(new(longText,longText),local,remote,true);var stressWindow=new Window{Content=stress};stressWindow.AppWindow.Resize(new(1000,700));stressWindow.Activate();await Task.Delay(200);
            Check(stress.Rows.Items.Count>3000,"long lines and full document retained in virtualized rows");stress.Rows.ScrollIntoView(stress.Rows.Items.Last());await Task.Delay(500);stress.UpdateLayout();
            Check(Find<TextBlock>(stress).Any(t=>t.Text=="END-OF-FILE"),"last line of long file is rendered and reachable");Check(stress.Rows.ActualHeight>0&&stress.Rows.ActualHeight<700,"comparison text has a bounded viewport");stress.Search("LINE-2000");await Task.Delay(500);Check(stress.MatchCount==1&&Find<TextBlock>(stress).Any(t=>t.Text.StartsWith("LINE-2000")),"search scrolls to and renders a match deep in long file");stressWindow.Close();
            var navigationView=new SFTPSyncComparisonView(new("start\nold\nkeep\nlast","start\ninsert\nnew\nkeep\nend"),local,remote,true);var navigationWindow=new Window{Content=navigationView};navigationWindow.AppWindow.Resize(new(1000,700));navigationWindow.Activate();await Task.Delay(200);
            Check(navigationView.DifferenceGroups==2,"aligned comparison groups replacements and insertions");navigationView.MoveDifference(true);Check(navigationView.DifferenceIndex==1,"next difference advances group");Click(Find<Button>(navigationView).Single(b=>b.Content as string=="Find…"));navigationView.Search("KEEP");Check(navigationView.MatchCount==1&&navigationView.SearchIndex==0&&navigationView.DifferenceIndex==1,"search is case insensitive and preserves difference cursor");Click(Find<Button>(navigationView).Single(b=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(b)=="Close search"));Check(Find<TextBox>(navigationView).Single().Text=="KEEP","closing search preserves query");Click(Find<Button>(navigationView).Single(b=>b.Content as string=="Find…"));Check(navigationView.MatchCount==1,"reopening search restores matching lines");navigationView.MoveSearch(true);Check(navigationView.SearchIndex==0,"matching-line search wraps");navigationView.MoveDifference(true);Check(navigationView.DifferenceIndex==0&&navigationView.SearchIndex==0,"difference wraps without changing search cursor");navigationView.Search("not-found");Check(navigationView.MatchCount==0&&navigationView.SearchIndex==-1,"no matching lines resets search navigation");navigationWindow.Close();
            comparison.Close();sync.Filter("PUBLIC");Check(sync.VisibleCount==1&&sync.Plan?.ChangeCount==2,"path filtering changes display without changing executable plan");sync.Filter("missing");Check(sync.VisibleCount==0&&Find<TextBlock>(tree).Any(t=>(t.Text.Contains("hidden by filters")||t.Text.Contains("筛选隐藏"))),"filtered changes stay disclosed in execution summary");sync.Filter("");
            ShowDirectorySync(session,remote);Check(ReferenceEquals(sync,synchronizationWindows[(session,remote)])&&sync.Plan!=null,"repeated entry reuses chosen roots and preview");
            sync.Configure(false,new(ComparesContents:true));Check(sync.Plan==null,"changing direction invalidates preview");var cancelledScan=sync.Scan();sync.Configure(true,new(ComparesContents:true,DeletesTargetOnly:true));await cancelledScan;Check(sync.Plan==null,"option changes cancel pending scan and discard stale results");await sync.Scan();
            if(Environment.GetCommandLineArgs().Contains("--sync-compact-preview")){more.IsChecked=true;await CaptureSyncPreview(native,"sync-compact.png");more.IsChecked=false;}
            if(Environment.GetCommandLineArgs().Contains("--sync-unified-preview")){sync.Show();await CaptureSyncPreview(native,"sync-preview.png");paths.Log("sync-preview-ready",new{checks});await Task.Delay(TimeSpan.FromMinutes(3));}
            Exception? observerError=null;int confirmations=0;
            sync.DialogObserver=dialog=>dialog.Opened+=async(_,_)=>{await Task.Delay(150);try{confirmations++;if(confirmations==1){Check(Find<ComboBox>(dialog).Single().SelectedIndex==0,"execution defaults to explicit replacement confirmation");Click(Find<Button>(dialog).First(b=>b.Name=="PrimaryButton"));}else{var text=Find<TextBox>(dialog).Single();Check(!dialog.IsPrimaryButtonEnabled,"mirror deletion confirmation starts disabled");text.Text="delete";await Task.Delay(80);Check(!dialog.IsPrimaryButtonEnabled,"mirror confirmation requires exact DELETE");text.Text="DELETE";await Task.Delay(80);Check(dialog.IsPrimaryButtonEnabled,"exact DELETE enables mirror confirmation");Click(Find<Button>(dialog).First(b=>b.Name=="PrimaryButton"));}}catch(Exception ex){observerError=ex;dialog.Hide();}};
            await sync.Submit();if(observerError!=null)throw observerError;Check(confirmations==2,"mirror requires separate execution and deletion confirmations");
            sync.Close();sync=null;Check(synchronizationWindows.Count==0,"closing sync window releases controller");
            using(var timeout=new CancellationTokenSource(TimeSpan.FromMinutes(3))){while(queue.Busy)await Task.Delay(30,timeout.Token);}
            Check(queue.DirectoryVersion(remote)>0,"mirror completion invalidates the affected remote listing");
            Check((await session.PreviewTextAsync(remote+"/PUBLIC.txt")).Text=="PUBLIC UPDATED"&&await session.InspectPathAsync(remote+"/extra.txt")==null,"closing window preserves queued replacement and mirror operations");
            ShowDirectorySync(session,remote);sync=synchronizationWindows[(session,remote)];sync.SetLocal(local);sync.Configure(true,new(ComparesContents:true));await sync.Scan();Check(sync.Plan?.ChangeCount==0,"no-change preview has no runnable changes");
            session.Dispose();await session.Completion;var disconnectDeadline=DateTime.UtcNow.AddSeconds(10);while(sync.Plan!=null&&DateTime.UtcNow<disconnectDeadline)await Task.Delay(50);Check(sync.Plan==null&&Find<Button>((DependencyObject)sync.NativeWindow.Content).Where(b=>b.Content as string is "Preview differences" or "预览差异").All(b=>!b.IsEnabled),"disconnect invalidates preview and disables submission");
            sync.Close();sync=null;transferCenter?.ClosePermanently();transferCenter=null;await transferRegistry.RetireAsync(session);paths.Log("sync-unified-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("sync-unified-acceptance",new{passed=false,checks,error=ex.ToString()});sync?.Close();transferCenter?.ClosePermanently();session?.Dispose();if(session!=null)await session.Completion;await transferRegistry.DisposeAsync();closeApproved=true;window.Close();}
    }
}
