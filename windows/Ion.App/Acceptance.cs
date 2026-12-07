using Ion.Platform;
using Microsoft.UI.Xaml.Controls;

namespace Ion.App;

public partial class App
{
    async Task Acceptance(bool restoreCheck)
    {
        async Task Wait(Func<bool> predicate, string label)
        {
            var deadline = System.Diagnostics.Stopwatch.StartNew();
            while (deadline.ElapsedMilliseconds < 15000) { try { if (predicate()) { paths.Log("w2-check", new { label, passed = true }); return; } } catch (InvalidOperationException) { } await Task.Delay(100); }
            throw new Exception("W2 acceptance timed out: " + label);
        }
        try
        {
            await Task.Delay(1500);
            if (restoreCheck)
            {
                paths.Log("restore-state", new { tabs = tabs.TabItems.Count, active = tabs.SelectedIndex, panes = Workspaces.Sum(w => w.Count), language = settings.Language });
                await Wait(() => tabs.TabItems.Count == 2 && Workspaces.First().Count == 2 && Workspaces.First().Direction == "rows" && settings.Appearance.FontSize == 18 && settings.Appearance.Theme == "terminal" && settings.Appearance.TerminalThemeId=="ghostty:Gruvbox Dark" && settings.Language == "en-US" && tabs.SelectedIndex == 0, "restart restores settings, tab order, split and active tab");
                foreach (TabViewItem item in tabs.TabItems)
                {
                    tabs.SelectedItem = item;
                    var workspace = (WorkspaceView)item.Tag;
                    await Wait(() => workspace.Running && workspace.Active.Rendered && workspace.Active.ThemeFrame().Background==settings.Appearance.Background, "restored shell starts on tab activation with saved theme");
                }
                tabs.SelectedIndex = 0;
                SaveWorkspace();
                paths.Log("w2-acceptance", new { passed = true, phase = "restart" });
            }
            else
            {
                await Wait(() => CurrentWorkspace?.Running == true && CurrentWorkspace.Active.Rendered, "initial shell starts");
                await CheckTitleBar(true);
                await CheckTerminalLayout(CurrentWorkspace!,"single-pane");
                await CheckEndedStatus();
                // U1: changing header presentation must preserve the retained session and its output.
                var retained=CurrentWorkspace!;var retainedTab=(TabViewItem)tabs.SelectedItem;
                retained.Active.SendCommand("echo U1_RETAINED_SESSION");
                await Wait(()=>retained.Active.Snapshot().Split(Environment.NewLine).Any(line=>line=="U1_RETAINED_SESSION"),"single-tab terminal receives marker");
                await Wait(()=>tabs.Visibility==Microsoft.UI.Xaml.Visibility.Collapsed && shell.Caption.Text==retained.Title,"single tab uses plain title");
                NewTab(new(){Title="U1 temporary",Profiles=["cmd"]});var temporary=CurrentWorkspace!;var temporaryTab=(TabViewItem)tabs.SelectedItem;
                await Wait(()=>temporary.Running && tabs.Visibility==Microsoft.UI.Xaml.Visibility.Visible,"second tab reveals titlebar tabs");
                await CheckTitleBar(false);
                tabs.SelectedItem=retainedTab;tabs.TabItems.Remove(temporaryTab);temporary.Dispose();
                await Wait(()=>ReferenceEquals(CurrentWorkspace,retained) && retained.Running && retained.Active.Snapshot().Contains("U1_RETAINED_SESSION") && tabs.Visibility==Microsoft.UI.Xaml.Visibility.Collapsed,"1-2-1 preserves session and output");
                paths.Log("u1-acceptance",new{passed=true,phase="single-multiple-single"});
                // U2: search only summaries, menu hints use actual bindings, and pages return focus.
                SSHConnectionSummary[] sample=[new("prod","Production","alice@example.com",false,"ops"),new("fav","Favorite","bob@server",true,"")];
                if(FindConnections(sample,"EXAMPLE").Single().Alias!="prod" || FindConnections(sample,"missing").Length!=0 || FindConnections(sample,"").First().Alias!="fav")throw new Exception("Connection search failed");
                if(retainedTab.ContextFlyout is not MenuFlyout context || context.Items.Count!=4)throw new Exception("Tab context menu missing");
                if(menuLabels.Single(x=>x.Key=="newTab").Item.KeyboardAcceleratorTextOverride!=settings.Shortcuts["newTab"])throw new Exception("Shortcut hint drift");
                var page=new ContentDialog{Title="U2 test page",Content=new TextBlock{Text="Temporary acceptance page"}};
                dialogOpen=true;var pageTask=PresentServicePage(page);
                await Wait(()=>shell.Page.Visibility==Microsoft.UI.Xaml.Visibility.Visible,"service page displayed");
                closePage!();await pageTask;dialogOpen=false;FocusSelected();
                await Wait(()=>shell.Page.Visibility==Microsoft.UI.Xaml.Visibility.Collapsed && retained.Active.InputFocused,"service page returns terminal focus");
                ShowConnectionPicker();
                await Wait(()=>pickerSearch is {FocusState: not Microsoft.UI.Xaml.FocusState.Unfocused},"connection picker search focused");
                pickerHosts!.ItemsSource=sample;
                await vault!.LockAsync();
                await Wait(()=>pickerHosts.Items.Count==0 && !pickerVisible,"vault lock clears and dismisses connection picker");
                await Wait(()=>retained.Active.InputFocused,"picker dismissal returns terminal focus");
                paths.Log("u2-acceptance",new{passed=true,phase="search-menu-focus"});
                await CheckU4();
                await CheckU5c();
                await CheckTabSwitching();
                await CheckSessionTitles();

                NewTab(new() { Title = "W2 cmd", Profiles = ["cmd"] }); var commandTab = CurrentWorkspace!;
                await Wait(() => commandTab.Running, "second tab starts independent cmd");
                commandTab.Add(settings.Profile("cmd"));
                await CheckTerminalLayout(commandTab,"column-split");commandTab.ToggleDirection();
                await CheckTerminalLayout(commandTab,"row-split");
                await Wait(() => commandTab.Active.Running, "split starts independent shell");
                // Use real input and output, then switch tabs and change presentation without restarting sessions.
                commandTab.Active.SendCommand("echo W2_PANE_MARKER");
                await Wait(() => commandTab.Active.Snapshot().Split(Environment.NewLine).Any(line => line == "W2_PANE_MARKER"), "active split receives exact shell output");
                var first = (TabViewItem)tabs.TabItems[0]; tabs.SelectedItem = first;
                await Wait(() => !CurrentWorkspace!.Active.Snapshot().Contains("W2_PANE_MARKER"), "other tab output remains isolated");
                var moved = (TabViewItem)tabs.TabItems[1]; tabs.TabItems.RemoveAt(1); tabs.TabItems.Insert(0, moved); tabs.SelectedItem = moved;
                var candidate = Capture() with { Appearance = settings.Appearance with { FontSize = 18, Theme = "terminal",TerminalThemeId="ghostty:Gruvbox Dark", FontFamily = "Courier New" }, Language = "en-US" };
                uint beforeAppearance = commandTab.Active.FrameCount;
                ApplyAndSave(candidate);
                await Wait(() => commandTab.Active.Snapshot().Contains("W2_PANE_MARKER") && commandTab.Active.Running && commandTab.Active.Rendered && commandTab.Active.FrameCount > beforeAppearance, "appearance and tab reorder preserve terminal state");
                await CheckTerminalLayout(commandTab,"light-theme-font-change");
                SaveWorkspace(); var reloaded = store.Load();
                if (reloaded.Warning != null || reloaded.Value.Workspaces.Length != 2 || reloaded.Value.Workspaces[0].Profiles.Length != 2) throw new Exception("Workspace persistence failed");
                paths.Log("w2-acceptance", new { passed = true, phase = "save", tabs = tabs.TabItems.Count, panes = Workspaces.Sum(w => w.Count) });
            }
            saveTimer.Stop(); closeApproved = true; window.Close();
        }
        catch (Exception ex) { paths.Log("w2-acceptance", new { passed = false, type = ex.GetType().Name, error=ex.Message }); ShowError(ex.Message); }
    }
}
