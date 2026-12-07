using System.Runtime.InteropServices;
using Ion.Platform;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    [DllImport("user32.dll", ExactSpelling = true)]
    static extern void keybd_event(byte key, byte scanCode, uint flags, nuint extraInfo);

    [DllImport("user32.dll", ExactSpelling = true)]
    static extern nint GetForegroundWindow();

    static void PressPreviewKey(nint target, byte key, byte modifier = 0)
    {
        if (target == 0 || GetForegroundWindow() != target)
            throw new InvalidOperationException("Keyboard acceptance needs its test window in the foreground.");
        if (modifier != 0) keybd_event(modifier, 0, 0, 0);
        keybd_event(key, 0, 0, 0);
        keybd_event(key, 0, 2, 0);
        if (modifier != 0) keybd_event(modifier, 0, 2, 0);
    }

    internal async Task<int> CheckAlignedBrowser(string local,string directory,Action<string> log)
    {
        int checks=0;Exception? failure=null;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;log(label);}
        async Task Wait(Func<bool> test){var until=DateTime.UtcNow.AddSeconds(30);while(!test()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(30);}if(!test())throw new Exception("Aligned browser condition timed out");}
        void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var item in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return item;}
        Begin(directory);await Wait(()=>resolved==directory&&!Listing);Check(!Find<TabView>(Surface!).Any(),"single file surface has no internal tabs");Check(hiddenFiles.IsLoaded&&entries.AllowDrop,"hidden-file switch is direct and drop target is enabled");
        ManagementDialogObserver=d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<TextBox>(d).Any());var field=Find<TextBox>(d).Single();field.Text="../escape";Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));await Wait(()=>d.IsPrimaryButtonEnabled&&Find<TextBlock>(d).Any(t=>t.Text.Contains("Invalid POSIX")));Check(field.Text=="../escape","invalid directory name keeps the initiating form and input");field.Text="created";Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;d.Hide();}};};
        await ManageEntry("create");await Wait(()=>!Listing&&browserState.Visible.Any(e=>e.Name=="created"));Check(true,"native create-directory confirmation updates the listing");
        int before=queue.Snapshot.Length;ManagementDialogObserver=d=>{if(d==null)return;d.Opened+=(_,_)=>d.Hide();};await ConfirmDroppedPaths([local],directory,fileSelectionRevision,CancellationToken.None);Check(queue.Snapshot.Length==before,"cancel dropped upload creates no transfer");
        ManagementDialogObserver=d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<Button>(d).Any(b=>b.Name=="PrimaryButton"));Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;d.Hide();}};};
        await ConfirmDroppedPaths([local],directory,fileSelectionRevision,CancellationToken.None);await Wait(()=>queue.Snapshot.Length>before&&queue.Snapshot.Last().Transfer.Result.IsCompletedSuccessfully);await Wait(()=>!Listing&&browserState.Visible.Any(e=>e.Name==Path.GetFileName(local)));Check(true,"confirmed drop submits to fixed target and completion refreshes directory automatically");
        browserState.SelectOnly(Path.GetFileName(local));RestoreVisibleSelection();Check(pickDownload.IsEnabled,"uploaded regular file is downloadable from unified button");
        ManagementDialogObserver=d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<TextBox>(d).Any());Find<TextBox>(d).Single().Text="renamed.txt";Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;d.Hide();}};};await ManageEntry("rename");await Wait(()=>!Listing&&browserState.Visible.Any(e=>e.Name=="renamed.txt"));Check(true,"native rename refreshes and retains remote contents");
        Window? preview = null;
        int opened = 0;
        PreviewObserver = window => { preview = window; opened++; };
        void Select(params string[] names)
        {
            browserState.ClearSelection();
            browserState.SelectVisible(names);
            RestoreVisibleSelection();
        }
        void FocusFile(string name)
        {
            var row = entries.Items.OfType<SFTPBrowserRow>().Single(item => item.Entry.Name == name);
            entries.ScrollIntoView(row);
            entries.UpdateLayout();
            Check(entries.ContainerFromItem(row) is ListViewItem item && item.Focus(FocusState.Programmatic),
                "a realized file row receives native keyboard focus");
        }
        Select("created");
        FocusFile("created");
        await Wait(() => GetForegroundWindow() == ownerWindow);
        PressPreviewKey(ownerWindow, 0x20);
        await Task.Delay(150);
        Check(opened == 0 && resolved == directory, "Space on a directory does not open or navigate");
        FocusFile("renamed.txt");
        Select("created", "renamed.txt");
        PressPreviewKey(ownerWindow, 0x20);
        await Task.Delay(150);
        Check(opened == 0, "Space with multiple selected rows does not open a preview");
        Select("renamed.txt");
        filter.Focus(FocusState.Programmatic);
        PressPreviewKey(ownerWindow, 0x20);
        await Wait(() => filter.Text.Contains(' '));
        Check(opened == 0, "Space stays in the filter input");
        filter.Text = "";
        path.Focus(FocusState.Programmatic);
        PressPreviewKey(ownerWindow, 0x20);
        await Wait(() => path.Text.Contains(' '));
        Check(opened == 0, "Space stays in the path input");
        FocusFile("renamed.txt");
        Select("renamed.txt");
        PressPreviewKey(ownerWindow, 0x20, 0x11);
        await Task.Delay(150);
        Check(opened == 0, "Ctrl+Space keeps native selection behavior");
        Select("renamed.txt");
        PressPreviewKey(ownerWindow, 0x20, 0x10);
        await Task.Delay(150);
        Check(opened == 0, "Shift+Space keeps native selection behavior");
        Select("renamed.txt");
        PressPreviewKey(ownerWindow, 0x20);
        await Wait(() => preview?.Content is DependencyObject root &&
            Find<RichEditBox>(root).Any(editor => editor.TextDocument.GetRange(0, 13).Text == "PUBLIC SEARCH"));
        Check(opened == 1, "native unmodified Space opens the read-only file preview");
        var content = (DependencyObject)preview!.Content;
        Check(preview.ExtendsContentIntoTitleBar && Find<TitleBar>(content).Single().Title == preview.Title &&
            preview.AppWindow.TitleBar.BackgroundColor == previewThemeBrushes!["ApplicationPageBackgroundThemeBrush"].Color,
            "preview uses Ion's shared title bar and file title");
        var editor = Find<RichEditBox>(content).Single();
        var searchBar = Find<FlowPanel>(content).Single(panel => panel.Name == "PreviewSearchBar");
        var matchCount = Find<TextBlock>(content).Single(block => block.Name == "PreviewMatchCount");
        Check(searchBar.Visibility == Visibility.Collapsed && editor.IsReadOnly, "preview opens with search collapsed");
        nint previewHandle = WinRT.Interop.WindowNative.GetWindowHandle(preview);
        await Wait(() => GetForegroundWindow() == previewHandle);
        PressPreviewKey(previewHandle, 0x46, 0x11);
        await Wait(() => searchBar.Visibility == Visibility.Visible);
        var query = Find<TextBox>(content).Single(input => input.Name == "PreviewQuery");
        query.Text = "SEARCH";
        await Wait(() => matchCount.Text == "1/2");
        Click(Find<Button>(content).Single(b => b.Name == "PreviewNextMatch"));
        await Wait(() => matchCount.Text == "2/2");
        Check(editor.TextDocument.Selection.Text == "SEARCH", "search selects the next exact match");
        var viewport = Find<ScrollViewer>(editor).First();
        await Wait(() => viewport.VerticalOffset > 0);
        double scroll = viewport.VerticalOffset;
        int start = editor.TextDocument.Selection.StartPosition, end = editor.TextDocument.Selection.EndPosition;
        var previewText = Find<SFTPPreviewText>(content).Single();
        var beforeColor = editor.TextDocument.GetRange(start, end).CharacterFormat.ForegroundColor;
        previewText.Apply(new("ok", "fixture", [new(start, end, "keyword")]));
        Check(editor.TextDocument.GetRange(start, end).CharacterFormat.ForegroundColor != beforeColor,
            "syntax colors the existing preview editor");
        previewText.Apply(null);
        await Task.Delay(100);
        Check(editor.TextDocument.GetRange(start, end).CharacterFormat.ForegroundColor == beforeColor &&
            editor.TextDocument.Selection.StartPosition == start && editor.TextDocument.Selection.EndPosition == end &&
            Math.Abs(viewport.VerticalOffset - scroll) <= 2, "switching syntax preserves selection and scroll");

        Click(Find<Button>(content).Single(b => b.Name == "PreviewPreviousMatch"));
        await Wait(() => matchCount.Text == "1/2");
        PressPreviewKey(previewHandle, 0x1B);
        await Wait(() => searchBar.Visibility == Visibility.Collapsed);
        Check(true, "Ctrl+F, match navigation and Escape work in the preview");
        var wrap = Find<ToggleButton>(content).Single(b => b.Name == "PreviewWrap");
        wrap.IsChecked = false;
        Check(editor.TextWrapping == TextWrapping.NoWrap, "turning wrap off allows horizontal reading");
        wrap.IsChecked = true;
        Check(editor.TextWrapping == TextWrapping.Wrap, "turning wrap on uses the same editor");

        PreviewSelected();
        Check(opened == 1 && previewWindows.Count == 1 && query.Text == "SEARCH",
            "reopening the same file reuses the window and keeps its search");
        Begin(directory + "/created");
        await Wait(() => !Listing && resolved == directory + "/created");
        Check(editor.TextDocument.GetRange(0, 13).Text == "PUBLIC SEARCH",
            "preview survives navigation without switching its source");
        preview.Close();
        Begin(directory);await Wait(()=>!Listing&&resolved==directory);browserState.SelectOnly("renamed.txt");RestoreVisibleSelection();ManagementDialogObserver=d=>{if(d==null)return;d.Opened+=async(_,_)=>{try{await Wait(()=>Find<Button>(d).Any(b=>b.Name=="PrimaryButton"));Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;d.Hide();}};};await ManageEntry("delete");await Wait(()=>!Listing&&!browserState.Visible.Any(e=>e.Name=="renamed.txt"));Check(true,"explicit native delete removes only selected fixture file");ManagementDialogObserver=null;PreviewObserver=null;if(failure!=null)throw failure;return checks;
    }
}
public partial class App
{
    async Task SFTPAlignmentAcceptance()
    {
        SSHSession? session=null;SFTPBrowserDialog? browser=null;
        try
        {
            await Task.Delay(500);UILanguage.Current="en-US";session=new([new SSHHost{Connection=new(){Alias="PUBLIC-aligned-ui",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            string directory="/uploads/aligned-ui-"+Guid.NewGuid().ToString("N");await session.MakeDirectoryAsync("/uploads",directory.Split('/').Last());string local=Path.Combine(paths.Data,"PUBLIC dropped.txt");File.WriteAllText(local, "PUBLIC SEARCH SNAPSHOT\r\n" + string.Concat(Enumerable.Repeat("Line for scrolling\r\n", 100)) + "PUBLIC SEARCH AGAIN");var queue=transferRegistry.GetQueue(session,paths.Data);browser=new(root.XamlRoot,root.RequestedTheme,session,paths.Data,WinRT.Interop.WindowNative.GetWindowHandle(window),queue,()=>ShowTransfers(session),FileDialogState);browser.ApplyPreviewTheme(root,chromeBrushes);var surface=browser.Attach();shell.Page.Visibility=Visibility.Visible;shell.TerminalHost.Visibility=Visibility.Collapsed;shell.ContentHost.Content=surface;
            int checks=await browser.CheckAlignedBrowser(local,directory,label=>paths.Log("sftp-alignment-check",new{label}));
            await queue.EnqueueSelectionsAsync(true,[new(local,directory+"/conflict.txt")],"seed");File.WriteAllText(local,"PUBLIC REPLACEMENT FROM DIALOG");var pending=queue.EnqueueSelectionsAsync(true,[new(local,directory+"/conflict.txt")],"Conflict UI");var until=DateTime.UtcNow.AddSeconds(30);while(queue.Conflicts.Length==0&&DateTime.UtcNow<until)await Task.Delay(30);if(queue.Conflicts.Length!=1)throw new Exception("Missing conflict");ShowTransfers(session);while(((FrameworkElement)transferCenter!.NativeWindow.Content).XamlRoot==null)await Task.Delay(30);await Task.Delay(150);
            static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var item in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return item;}
            if(!await PresentSFTPConflict(session,d=>{if(d!=null)d.Opened+=(_,_)=>d.Hide();})||pending.IsCompleted)throw new Exception("Automatic conflict presentation did not defer");checks++;
            if(await PresentSFTPConflict(session,d=>throw new Exception("Deferred conflict was presented again")))throw new Exception("Later repeated an automatic prompt");checks++;
            transferCenter!.ConflictDialogObserver=d=>{if(d!=null)d.Opened+=(_,_)=>d.Hide();};await transferCenter.ResolveConflict();if(pending.IsCompleted||queue.Conflicts.Length!=1)throw new Exception("Later resolved conflict");checks++;
            transferCenter.ConflictDialogObserver=d=>{if(d!=null)d.Opened+=async(_,_)=>{await Task.Delay(120);Find<ComboBox>(d).Single().SelectedIndex=2;var button=Find<Button>(d).First(b=>b.Name=="PrimaryButton");((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();};};await transferCenter.ResolveConflict();await pending.WaitAsync(TimeSpan.FromSeconds(30));if((await session.PreviewTextAsync(directory+"/conflict.txt")).Text!="PUBLIC REPLACEMENT FROM DIALOG")throw new Exception("Conflict choice not applied");checks++;
            transferCenter.Refresh();await Task.Delay(150);int compactRows=transferCenter.RowCount;
            var expand=Find<Button>((DependencyObject)transferCenter.NativeWindow.Content).First(b=>b.Content as string=="▸");((IInvokeProvider)new ButtonAutomationPeer(expand).GetPattern(PatternInterface.Invoke)).Invoke();await Task.Delay(100);if(transferCenter.RowCount<=compactRows)throw new Exception("Collapsed batch did not reveal its files");checks++;
            int expandedRows=transferCenter.RowCount;var disclosure=Find<Button>((DependencyObject)transferCenter.NativeWindow.Content).First(b=>b.Content as string=="▾");((IInvokeProvider)new ButtonAutomationPeer(disclosure).GetPattern(PatternInterface.Invoke)).Invoke();await Task.Delay(100);if(transferCenter.RowCount!=compactRows)throw new Exception("Batch disclosure did not restore compact list");checks++;
            ((IInvokeProvider)new ButtonAutomationPeer(expand).GetPattern(PatternInterface.Invoke)).Invoke();await Task.Delay(100);if(transferCenter.RowCount!=expandedRows)throw new Exception("Batch disclosure changed task ownership");checks++;
            if(Environment.GetCommandLineArgs().Contains("--transfer-center-preview")){paths.Log("transfer-center-preview-ready",new{checks});await Task.Delay(TimeSpan.FromSeconds(90));}
            if(Environment.GetCommandLineArgs().Contains("--sftp-alignment-preview"))
            {
                transferCenter.ClosePermanently();transferCenter=null;await browser.StopAsync();browser=null;shell.ContentHost.Content=null;shell.Page.Visibility=Visibility.Collapsed;shell.TerminalHost.Visibility=Visibility.Visible;
                AttachExternal(new(){Connection=new(){Alias="PUBLIC-aligned-ui",Hostname="127.0.0.1",Port=22324,User="fixture"}},session,null,null,null);filesPreferred=true;UpdateFilePanel();paths.Log("sftp-alignment-preview-ready",new{checks});return;
            }
            transferCenter.ClosePermanently();transferCenter=null;await browser.StopAsync();await transferRegistry.RetireAsync(session);session.Dispose();await session.Completion;if(SSHSession.ActiveNativeSessions!=0||SSHSession.ActiveNativeSFTPHandles!=0||SSHSession.ActiveNativeSFTPSubsystems!=0)throw new Exception("Native handles leaked");checks++;paths.Log("sftp-alignment-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("sftp-alignment-acceptance",new{passed=false,error=ex.ToString()});transferCenter?.ClosePermanently();transferCenter=null;if(browser!=null)await browser.StopAsync();await transferRegistry.DisposeAsync();session?.Dispose();if(session!=null)await session.Completion;closeApproved=true;window.Close();}
    }
}
