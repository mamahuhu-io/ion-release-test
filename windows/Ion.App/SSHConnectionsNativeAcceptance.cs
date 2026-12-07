using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    internal async Task<int> CheckNative()
    {
        int checks=0;Exception? failure=null;void Check(bool ok,string message){if(!ok)throw new Exception(message);checks++;}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(20);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(40);}if(!ready())throw new Exception("SV2 condition timeout");}
        await Wait(()=>list.IsLoaded&&list.Items.Count>=3);Check(native!.ExtendsContentIntoTitleBar&&Find<TitleBar>(nativeSurface!).Count()==1,"native manager uses common custom caption");Check(columns.ColumnDefinitions.Count==2&&columns.ActualWidth>500,"manager has native two-column layout");
        Check(categories.Children.Count==3&&categoryButtons.Count(b=>b.IsChecked==true)==1,"sidebar has three exclusive category buttons");
        Check(!sidebar.Children.Contains(category)&&!sidebar.Children.Contains(source)&&sidebar.Children.IndexOf(categories)<sidebar.Children.IndexOf(groups),"search categories groups and list replace stacked dropdowns");
        ((IToggleProvider)new ToggleButtonAutomationPeer(categoryButtons[1]).GetPattern(PatternInterface.Toggle)).Toggle();Check(category.SelectedIndex==1&&list.Items.Count==1,"favorite segment filters actual hosts");((IToggleProvider)new ToggleButtonAutomationPeer(categoryButtons[1]).GetPattern(PatternInterface.Toggle)).Toggle();Check(categoryButtons[1].IsChecked==true,"selected category cannot toggle off");((IToggleProvider)new ToggleButtonAutomationPeer(categoryButtons[0]).GetPattern(PatternInterface.Toggle)).Toggle();
        groups.SelectedItem=groups.Items.OfType<GroupOption>().Single(g=>g.Ungrouped);Check(list.Items.OfType<SSHConnectionRow>().All(r=>r.Entry.GroupId==null),"ungrouped selection stays available in group picker");category.SelectedIndex=1;Check(list.Items.Count==0,"group and favorite filters combine");ClearFilters();
        SetSidebarWidth(320);Check(columns.ColumnDefinitions[0].Width.Value>=240,"host list width is bounded and adjustable");SetSidebarWidth(280);
        var bounds=native.AppWindow;var work=Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(bounds.Id,Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;Check(bounds.Position.X>=work.X&&bounds.Position.Y>=work.Y&&bounds.Position.X+bounds.Size.Width<=work.X+work.Width&&bounds.Position.Y+bounds.Size.Height<=work.Y+work.Height,"manager fits work area");
        var externalRow=list.Items.OfType<SSHConnectionRow>().Single(r=>!r.Entry.Managed&&r.Entry.Alias=="B1");list.SelectedItem=externalRow;Check(detailTitle.Text==externalRow.Title&&Find<TextBlock>(detailContent).Any(t=>t.Text==externalRow.Entry.Connection.Hostname),"structured external detail renders target");var original=File.ReadAllBytes(externalRow.Entry.SourcePath);var before=SSHSyncCodec.Project(await vault.SnapshotAsync());
        DialogObserver=d=>d.Opened+=async(_,_)=>{try{await Wait(()=>Find<TextBox>(d).Any(t=>t.Header as string=="Display name"));Find<TextBox>(d).Single(t=>t.Header as string=="Display name").Text="External local title";Check(!Find<TextBox>(d).Any(t=>t.Header as string=="Hostname"),"external organization cannot edit config fields");Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        Click(organizeButton);await Wait(()=>!Busy&&list.Items.OfType<SSHConnectionRow>().Any(r=>r.Entry.Title=="External local title"));Check(File.ReadAllBytes(externalRow.Entry.SourcePath).AsSpan().SequenceEqual(original),"external UI organization leaves source untouched");var after=SSHSyncCodec.Project(await vault.SnapshotAsync());Check(before.Count==after.Count&&before.All(p=>after[p.Key].AsSpan().SequenceEqual(p.Value)),"external UI organization leaves cloud projection unchanged");
        list.SelectedItems.Clear();list.SelectedItems.Add(list.Items.OfType<SSHConnectionRow>().Single(r=>r.Entry.Managed&&r.Entry.Alias=="A2"));list.SelectedItems.Add(list.Items.OfType<SSHConnectionRow>().Single(r=>r.Entry.Managed&&r.Entry.Alias=="plain"));Check(detailTitle.Text.Contains("2")&&!connectButton.IsEnabled&&moveButton.IsEnabled,"multi-select offers organization without connection");
        query.Text="not-present";await Wait(()=>list.Items.Count==0);Check(detailTitle.Text=="No matching hosts","search empty state is explicit");ClearFilters();await Wait(()=>list.Items.Count>=3);
        int groupScreens=0;DialogObserver=d=>d.Opened+=async(_,_)=>{try{await Wait(()=>Find<Button>(d).Any(b=>b.Name=="CloseButton"));if(d.Title as string=="Manage groups"){groupScreens++;var entries=Find<ListView>(d).Single();if(groupScreens==1){entries.SelectedIndex=0;Check(entries.Items.Count==1,"native group manager lists actual groups");Click(Find<Button>(d).Single(b=>b.Content as string=="Edit selected…"));}else{Check(entries.Items.Cast<object>().Any(g=>g.ToString()!.Contains("renamed")),"group editor result returns to manager");Click(Find<Button>(d).First(b=>b.Name=="CloseButton"));}}else{Find<TextBox>(d).Single(t=>t.Header as string=="Group name").Text="PUBLIC renamed";Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}}catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}};
        await ManageGroups();if(failure!=null)throw failure;Check(groupScreens==2,"group manager closes without changing hosts");
        list.SelectedItem=list.Items.OfType<SSHConnectionRow>().Single(r=>r.Entry.Managed&&r.Entry.Alias=="A2");DialogObserver=null;return checks;
    }
}
public partial class App
{
    async Task SSHConnectionsNativeAcceptance()
    {
        int checks=0;Exception? failure=null;
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(45);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(50);}if(!ready())throw new Exception("SV2 native timeout");}
        void Check(bool ok,string text){if(!ok)throw new Exception(text);checks++;paths.Log("sv2-check",new{text});}
        try
        {
            var args=Environment.GetCommandLineArgs();int index=Array.IndexOf(args,"--sv2-fixture-fingerprint");if(index<0||index+1>=args.Length)throw new Exception("Explicit public fixture fingerprint required");string fingerprint=args[index+1];
            await Task.Delay(500);UILanguage.Current="en-US";EnsureVault();await vault!.CreateAsync("PUBLIC-SV2-UI");await vault.EditAsync(d=>{d.AddGroup("PUBLIC group");d.Upsert(new(){Connection=new(){Alias="A2",Hostname="vault.invalid"}},"中文服务器",d.GroupChoices.Single().Id.ToString(),"linux",true);d.MarkConnected("A2");d.Upsert(new(){Connection=new(){Alias="plain",Hostname="plain.invalid"}});});
            string home=Path.Combine(paths.Data,"external-home");Directory.CreateDirectory(Path.Combine(home,".ssh"));File.WriteAllText(Path.Combine(home,".ssh","config"),"Host A2\n HostName 127.0.0.1\n User fixture\n Port 22324\n PreferredAuthentications password\nHost B1\n HostName metadata.invalid\n");sshCatalogHomeOverride=home;sshCatalogSystemOverride=Path.Combine(home,"no-system");
            await ShowSSH();var manager=sshManager!;Check(manager.NativeWindow!=null&&shell.TerminalHost.Visibility==Visibility.Visible&&!dialogOpen,"native management keeps terminal visible and usable");await ShowSSH();Check(ReferenceEquals(manager,sshManager),"repeated open reuses native window");
            var original=settings;foreach(bool light in new[]{true,false}){var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});Check(((FrameworkElement)manager.NativeWindow!.Content).RequestedTheme==(light?ElementTheme.Light:ElementTheme.Dark),"native manager theme follows terminal "+light);}ApplyAndSave(original);UILanguage.Current="en-US";
            checks+=await manager.CheckNative();
            if(args.Contains("--sv2-preview"))await CaptureSyncPreview(manager.NativeWindow!,"sv2-manager.png");
            bridgeDialogObserver=(d,kind)=>d.Opened+=async(_,_)=>{try{await Task.Delay(100);if(kind=="host-key"){if(!Find<TextBlock>(d).Any(t=>t.Text.Contains(fingerprint)))throw new Exception("Fixture fingerprint mismatch");}else if(kind=="credentials"){foreach(var p in Find<PasswordBox>(d))p.Password="PUBLIC-SFTP-FIXTURE";}else throw new Exception("Unexpected dialog "+kind);((IInvokeProvider)new ButtonAutomationPeer(Find<Button>(d).First(b=>b.Name=="PrimaryButton")).GetPattern(PatternInterface.Invoke)).Invoke();}catch(Exception ex){failure=ex;d.Hide();}};
            checks+=await manager.CheckPage();await Wait(()=>!manager.Busy&&CurrentWorkspace?.Active.RemoteSSH?.Ready.IsCompletedSuccessfully==true);Check(!vault.IsUnlocked&&CurrentWorkspace!.Active.CatalogSource is{Managed:false,Alias:"A2"},"native connect callback uses external source while locked");Check(ReferenceEquals(manager,sshManager)&&manager.NativeWindow!=null,"connecting keeps management window alive");
            var remote=CurrentWorkspace!.Active.RemoteSSH!;var local=Path.Combine(paths.Data,"PUBLIC-native-download.txt");var transfer=await remote.TransferFileAsync(false,local,"/readme.txt",paths.Data);await transfer.Result;Check(File.ReadAllText(local)=="PUBLIC SFTP FIXTURE","native manager connection shares real SFTP session");manager.CloseWindow();await Wait(()=>sshManager==null);Check(remote.Running,"closing manager preserves established connection");
            var sessions=Workspaces.SelectMany(w=>w.Sessions).Distinct().ToArray();await RetireFileSessions(sessions);foreach(var session in sessions)session.Dispose();await Task.WhenAll(sessions.Select(s=>s.Completion));Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0,"native manager lifecycle releases test resources");bridgeDialogObserver=null;paths.Log("sv2-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){bridgeDialogObserver=null;sshManager?.CloseWindow(true);paths.Log("sv2-acceptance",new{passed=false,checks,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
