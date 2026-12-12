using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;

namespace Ion.App;

public partial class App : Application
{
    Window window = null!;
    TitleBarLayout? titleBarLayout;
    Grid root = null!;
    TabView tabs = null!;
    InfoBar message = null!;
    ComboBox profilePicker = null!;
    readonly List<(Button Button, string Key)> labels = [];
    AppSettings settings = new();
    AppPaths paths = null!;
    SettingsStore store = null!;
    SSHVaultService? vault;
    readonly DispatcherTimer syncTimer=new(){Interval=TimeSpan.FromSeconds(60)};
    readonly CancellationTokenSource syncLifetime=new();
    bool syncPolling;
    SSHTrustStore? sshTrust;
    readonly DispatcherTimer saveTimer = new() { Interval = TimeSpan.FromMilliseconds(500) };
    FileStream? instanceLock;
    Mutex? installationMutex;
    bool initialized, serviceDialogOpen, closing, closeApproved, readOnly;
    int fileDialogDepth;
    bool dialogOpen {get=>serviceDialogOpen||fileDialogDepth>0;set=>serviceDialogOpen=value;}
    void FileDialogState(bool active)=>fileDialogDepth=Math.Max(0,fileDialogDepth+(active?1:-1));
    WorkspaceView? CurrentWorkspace => (tabs.SelectedItem as TabViewItem)?.Tag as WorkspaceView;
    IEnumerable<WorkspaceView> Workspaces => tabs.TabItems.Cast<TabViewItem>().Select(t => (WorkspaceView)t.Tag);
    UILanguagePreferences? languagePreferences;
    bool Chinese => UILanguage.Current == "zh-CN";
    string T(string zh, string en) => UILanguage.L(zh,en);
    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) => { try { if(Environment.GetCommandLineArgs().Contains("--st3-acceptance"))paths?.Log("st3-unhandled",new{error=e.Exception.ToString()});if(Environment.GetCommandLineArgs().Contains("--st2-acceptance"))paths?.Log("st2-unhandled",new{error=e.Exception.ToString()});paths?.Log("unhandled", new { type = e.Exception.GetType().Name });if(Environment.GetCommandLineArgs().Contains("--sync-unified-acceptance"))paths?.Log("sync-unified-unhandled",new{error=e.Exception.ToString()});if(Environment.GetCommandLineArgs().Contains("--ux2b-acceptance"))paths?.Log("ux2b-unhandled",new{error=e.Exception.ToString()}); } catch { } };
    }
    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        installationMutex = new Mutex(false, "Local\\Ion.App." + Ion.Updates.ReleaseUpdate.Architecture);
        string[] argv = Environment.GetCommandLineArgs(); int dataIndex = Array.IndexOf(argv, "--data-dir");
        if (dataIndex >= 0 && dataIndex + 1 >= argv.Length) throw new ArgumentException("--data-dir requires a path.");
        if((argv.Contains("--st4-acceptance")||argv.Contains("--st3-acceptance")||argv.Contains("--st2-acceptance")||argv.Contains("--st1-acceptance")||argv.Contains("--ssh-form-acceptance")||argv.Contains("--ssh-experience-acceptance")||argv.Contains("--sv4-acceptance")||argv.Contains("--sv3-acceptance")||argv.Contains("--sv2-acceptance")||argv.Contains("--sync-unified-acceptance")||argv.Contains("--a2-directory-acceptance")||argv.Contains("--sftp-alignment-acceptance")||argv.Contains("--ssh-bridge-acceptance")||argv.Contains("--ssh-directory-acceptance")||argv.Contains("--ux1a-acceptance")||argv.Contains("--ux2a-acceptance")||argv.Contains("--ux2b-acceptance")||argv.Contains("--ux3-acceptance")||argv.Contains("--ux3-live-acceptance")) && (dataIndex<0 || Directory.Exists(argv[dataIndex+1])))throw new ArgumentException("SSH bridge acceptance requires a fresh explicit data directory.");
        if ((argv.Contains("--w2-acceptance") || argv.Contains("--u3-acceptance")) && dataIndex < 0) throw new ArgumentException("Acceptance requires isolated --data-dir.");
        if(argv.Contains("--u3-acceptance") && Directory.Exists(argv[dataIndex+1]))throw new ArgumentException("U3 acceptance requires a new data directory.");
        if(argv.Contains("--st1-reopen-check")&&(dataIndex<0||!File.Exists(Path.Combine(argv[dataIndex+1],"ST1-public-fixture.marker"))))throw new ArgumentException("ST1 reopen requires its owned fixture directory.");
        paths = new(dataIndex >= 0 ? argv[dataIndex + 1] : null);
        // The opt-in live A2 check uses the same OpenSSH configuration as its helper.
        if (dataIndex >= 0 && argv.Any(a => a.EndsWith("-acceptance", StringComparison.Ordinal) && a != "--a2-directory-acceptance"))
        {
            sshCatalogHomeOverride = Path.Combine(paths.Data, "external-home");
            sshCatalogSystemOverride = Path.Combine(paths.Data, "no-system-config");
        }
        try { instanceLock = paths.AcquireLock(); }
        catch (IOException)
        {
            window = new Window { Title = "Ion" }; window.Content = new TextBlock { Text = UILanguage.Legacy("此数据目录已由另一个 Ion 窗口使用。请返回该窗口。", "This data directory is already in use by another Ion window. Return to that window.", "system"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(24) }; window.Activate(); return;
        }
        store = new(paths);
        var loaded = store.Load();
        if (argv.Contains("--st4-acceptance"))
        {
            int index = Array.IndexOf(argv, "--st4-language");
            if (index < 0 || index + 1 >= argv.Length || !UILanguage.Supported.Any(language => language.Id == argv[index + 1]))
                throw new ArgumentException("ST4 acceptance requires a supported --st4-language.");
            store.Save(loaded.Value with { Language = argv[index + 1] });
            loaded = store.Load();
        }
        settings = loaded.Value; UILanguage.Current = settings.Language; readOnly = loaded.ReadOnly;languagePreferences=new(store,()=>settings);
        BuildWorkbench();
        profilePicker = new() { MinWidth = 150 };
        window = new Window { Title = "Ion — Windows" };
        AutomationProperties.SetName(tabs, "Terminal tabs");
        profilePicker.DisplayMemberPath = nameof(ShellProfile.Name); AutomationProperties.SetName(profilePicker, "New terminal profile");
        TerminalAlerts.Window=WinRT.Interop.WindowNative.GetWindowHandle(window);
        window.Activated+=(_,e)=>{TerminalAlerts.WindowActive=e.WindowActivationState!=WindowActivationState.Deactivated;foreach(var workspace in Workspaces)foreach(var pane in workspace.Views)pane.HostActivation(TerminalAlerts.WindowActive);};
        RefreshLabels(); RefreshProfiles(); ApplyChrome();
        tabs.AddTabButtonClick += (_, _) => Run(() => NewTab());
        tabs.TabCloseRequested += (sender, e) => _ = CloseTab(e.Tab);
        tabs.SelectionChanged += (_, _) => { UpdateFilePanel(); foreach (var t in tabs.TabItems.Cast<TabViewItem>()) ((WorkspaceView)t.Tag).SetActive(ReferenceEquals(t, tabs.SelectedItem)); UpdateTerminalChrome(); ScheduleSave(); FocusSelected(); };
        tabs.TabItemsChanged += (_, _) => { UpdateTerminalChrome(); ScheduleSave(); };
        root.KeyDown += (_, e) => { if (!e.Handled && !dialogOpen && e.Key == VirtualKey.F6) { CurrentWorkspace?.Active.FocusInput(); e.Handled = true; } if (!e.Handled && !dialogOpen && TryKey(e.Key, Modifiers())) e.Handled = true; };
        saveTimer.Tick += (_, _) => { saveTimer.Stop(); SaveWorkspace(); };
        if (settings.RestoreWorkspace && settings.Workspaces.Length > 0)
        {
            foreach (var state in settings.Workspaces) NewTab(state);
            tabs.SelectedIndex = Math.Clamp(settings.ActiveTab, 0, tabs.TabItems.Count - 1);
        }
        else NewTab();
        int initialTab = settings.RestoreWorkspace ? settings.ActiveTab : 0;
        bool initialSelectionApplied = false;
        root.Loaded += (_, _) =>
        {
            if (initialSelectionApplied) return; initialSelectionApplied = true;
            root.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
            {
                if (closing || tabs.TabItems.Count == 0) return;
                tabs.SelectedItem = tabs.TabItems[Math.Clamp(initialTab, 0, tabs.TabItems.Count - 1)];
                FocusSelected();
            });
        };
        initialized = true;
        window.ExtendsContentIntoTitleBar = true;
        window.AppWindow.TitleBar.PreferredHeightOption=Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        window.SetTitleBar(shell.Chrome);
        titleBarLayout=new(window,shell.Chrome,(kind,data)=>paths.Log(kind,data));
        window.Closed+=(_,_)=>titleBarLayout?.Dispose();
        window.Content = shell;
        UpdateTerminalChrome();
        var area = Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(window.AppWindow.Id, Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;
        int width = Math.Min(2200, area.Width - 80), height = Math.Min(1300, area.Height - 140);
        window.AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
        window.AppWindow.Closing += (sender, e) => { if (!closeApproved) { e.Cancel = true; _ = CloseWindow(); } };
        syncTimer.Tick+=async(_,_)=>
        {
            if(syncPolling || dialogOpen || closing || vaultWindow?.BlocksAutomaticSync==true || vault?.IsUnlocked!=true)return;
            syncPolling=true;try{await vault.TryAutomaticSyncAsync(syncLifetime.Token);}catch(OperationCanceledException){}finally{syncPolling=false;}
        };
        syncTimer.Start(); shellTimer.Start();
        window.Closed += (_, _) => { closing = true;StopUpdates();installationMutex?.Dispose();settingsWindow?.ClosePermanently();vaultWindow?.ClosePermanently();sshManager?.CloseWindow(true);foreach(var syncWindow in synchronizationWindows.Values.ToArray())syncWindow.Close();transferCenter?.ClosePermanently();_ = transferRegistry.DisposeAsync();foreach(var browser in fileBrowsers.Values)_ = browser.StopAsync(); shellTimer.Stop(); syncTimer.Stop();syncLifetime.Cancel(); saveTimer.Stop(); foreach (var w in Workspaces) w.Dispose(); vault?.Dispose(); sshTrust?.Dispose(); paths.Log("window-closed", new { }); instanceLock?.Dispose(); };
        bool updateStartupAcknowledged = false;
        void AcknowledgeUpdateStartup()
        {
            if (updateStartupAcknowledged || !root.IsLoaded) return;
            updateStartupAcknowledged = true;
            Ion.Updates.UpdateHandoff.SignalStartup(argv);
        }
        root.Loaded += (_, _) => AcknowledgeUpdateStartup();
        window.Activate();
        AcknowledgeUpdateStartup();
        _ = InitializeUpdates();
        if (loaded.Warning != null) ShowError(loaded.Warning);
        paths.Log("window-opened", new { tabs = tabs.TabItems.Count, architecture = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture.ToString() });
        if(argv.Contains("--sftp-alignment-acceptance"))_ = SFTPAlignmentAcceptance();
        if(argv.Contains("--ux3-live-acceptance"))_ = SSHConnectionsLiveAcceptance();
        if(argv.Contains("--st4-acceptance"))_ = SettingsLocalizationAcceptance();
        if(argv.Contains("--st3-acceptance"))_ = SettingsPreferencesAcceptance();
        if(argv.Contains("--st2-acceptance"))_ = SettingsWindowAcceptance();
        if(argv.Contains("--st1-acceptance"))_ = SettingsLanguageAcceptance(false);
        if(argv.Contains("--st1-reopen-check"))_ = SettingsLanguageAcceptance(true);
        if(argv.Contains("--ssh-form-acceptance"))_ = SSHFormAcceptance();
        if(argv.Contains("--ssh-experience-acceptance"))_ = SSHExperienceAcceptance();
        if(argv.Contains("--sv4-acceptance"))_ = SSHVaultSyncAcceptance();
        if(argv.Contains("--sv3-acceptance"))_ = SSHVaultAcceptance();
        if(argv.Contains("--sv2-acceptance"))_ = SSHConnectionsNativeAcceptance();
        if(argv.Contains("--ux3-acceptance"))_ = SSHConnectionsAcceptance();
        if(argv.Contains("--sync-unified-acceptance"))_ = DirectorySyncAcceptance();
        if(argv.Contains("--ux2b-acceptance"))_ = WorkflowAcceptance();
        if(argv.Contains("--ux2a-acceptance"))_ = TransferCenterAcceptance();
        if(argv.Contains("--ux1a-acceptance"))_ = SFTPBrowserAcceptance();
        if(argv.Contains("--u3-acceptance"))_ = U3Acceptance();
        if(argv.Contains("--ssh-bridge-acceptance"))_ = SSHBridgeAcceptance();
        if(argv.Contains("--ssh-directory-acceptance"))_ = SSHDirectoryAcceptance();
        if(argv.Contains("--a2-directory-acceptance"))_ = SFTPRealDirectoryAcceptance();
        if (argv.Contains("--w2-acceptance")) _ = Acceptance(argv.Contains("--w2-restore-check"));
    }
    Task ShowSSH()=>OpenSSHManager();
    void AddButton(Panel toolbar, string key, Action action)
    {
        var button = new Button(); button.Click += (_, _) => Run(action); toolbar.Children.Add(button); labels.Add((button, key));
    }
    void RefreshLabels()
    {
        var names = new Dictionary<string, string> { ["help"] = T("帮助", "Help"), ["diagnostics"] = T("诊断", "Diagnostics"), ["newTab"] = T("新标签", "New tab"), ["split"] = T("分屏", "Split"), ["direction"] = T("切换方向", "Direction"), ["closePane"] = T("关闭当前窗格", "Close pane"), ["rename"] = T("重命名", "Rename"), ["settings"] = T("设置", "Settings"), ["transcript"] = T("读取当前屏幕", "Read screen"), ["ssh"] = T("SSH 与保险库", "SSH vault"), ["sftp"] = T("SFTP 文件", "SFTP files"), ["sync"] = T("保险库同步", "Vault sync"), ["stopSSH"] = T("断开 SSH", "Disconnect SSH"), ["reconnectSSH"] = T("重新连接 SSH", "Reconnect SSH") };
        RefreshShellLabels();
        foreach (var (button, key) in labels) { button.Content = names[key]; AutomationProperties.SetName(button, names[key]); ToolTipService.SetToolTip(button, names[key] + (settings.Shortcuts.TryGetValue(key, out var chord) ? " · " + chord : "")); }
    }
    void RefreshProfiles() { profilePicker.ItemsSource = settings.Profiles; profilePicker.SelectedItem = settings.Profile(settings.DefaultProfile); RebuildProfileMenu(); }
    readonly Dictionary<string,SolidColorBrush> chromeBrushes=[];
    void ApplyChrome()
    {
        var theme=settings.Appearance.Colors;bool light=theme.IsLight;
        uint bg=theme.Background,fg=light?0x101010u:0xf5f5f5u;
        uint Blend(uint color,double amount)
        {uint target=light?0u:255u;uint C(int shift)=>(uint)Math.Round(((color>>shift)&255)*(1-amount)+target*amount);return C(16)<<16|C(8)<<8|C(0);}
        Windows.UI.Color Color(uint c)=>Windows.UI.Color.FromArgb(255,(byte)(c>>16),(byte)(c>>8),(byte)c);
        void Brush(uint color,params string[] keys)
        {foreach(string key in keys){if(!chromeBrushes.TryGetValue(key,out var brush)){brush=new();chromeBrushes[key]=brush;root.Resources[key]=brush;}brush.Color=Color(color);}}
        // Reuse brush instances so same-scheme theme changes update existing controls.
        Brush(bg,"ApplicationPageBackgroundThemeBrush","TabViewBackground","TabViewItemHeaderBackgroundSelected","TabViewItemHeaderBackgroundSelectedPointerOver","TabViewItemHeaderBackgroundSelectedPressed");
        Brush(Blend(bg,.045),"LayerFillColorDefaultBrush","TabViewItemHeaderBackground","TabViewItemHeaderBackgroundPointerOver");
        Brush(Blend(bg,.09),"TabViewItemHeaderBackgroundPressed","SubtleFillColorSecondaryBrush");
        Brush(fg,"TextFillColorPrimaryBrush","TabViewItemHeaderForeground","TabViewItemHeaderForegroundSelected","TabViewItemHeaderForegroundPointerOver","TabViewItemHeaderCloseButtonForeground","TabViewItemHeaderSelectedCloseButtonForeground","TabViewItemHeaderPointerOverCloseButtonForeground","TabViewItemIconForeground");
        root.Language=UILanguage.Current;
        AutomationProperties.SetName(tabs,T("终端标签","Terminal tabs"));AutomationProperties.SetName(profilePicker,T("新终端配置","New terminal profile"));
        root.RequestedTheme=light?ElementTheme.Light:ElementTheme.Dark;
        root.Background=chromeBrushes["ApplicationPageBackgroundThemeBrush"];shell.Chrome.Background=root.Background;shell.Chrome.Foreground=chromeBrushes["TextFillColorPrimaryBrush"];shell.TerminalHost.Background=root.Background;
        var chrome=window.AppWindow.TitleBar;
        chrome.BackgroundColor=chrome.ButtonBackgroundColor=chrome.InactiveBackgroundColor=chrome.ButtonInactiveBackgroundColor=Color(bg);
        chrome.ForegroundColor=chrome.ButtonForegroundColor=chrome.ButtonInactiveForegroundColor=Color(fg);
        chrome.ButtonHoverBackgroundColor=Color(Blend(bg,.1));chrome.ButtonPressedBackgroundColor=Color(Blend(bg,.16));chrome.ButtonHoverForegroundColor=chrome.ButtonPressedForegroundColor=Color(fg);
        transferCenter?.ApplyTheme(root,chromeBrushes);
        sshManager?.ApplyTheme(root,chromeBrushes);
        vaultWindow?.ApplyTheme(root,chromeBrushes);
        settingsWindow?.ApplyTheme(root,chromeBrushes);
        updateWindow?.ApplyTheme(root,chromeBrushes);
        foreach(var syncWindow in synchronizationWindows.Values.ToArray())syncWindow.ApplyTheme(root,chromeBrushes);
        foreach(var browser in fileBrowsers.Values)browser.ApplyPreviewTheme(root,chromeBrushes);
        UpdateTerminalChrome();
    }
    ShellProfile SelectedProfile => profilePicker.SelectedItem as ShellProfile ?? settings.Profile(settings.DefaultProfile);
    void NewTab(WorkspaceState? state = null)
    {
        if (tabs.TabItems.Count >= 12) throw new InvalidOperationException(T("最多打开 12 个标签。", "At most 12 tabs."));
        var inherited=state==null&&settings.Terminal.InheritTabDirectory?CurrentWorkspace?.Active.InheritedProfile(SelectedProfile):null;
        state ??= new() { Title = SelectedProfile.Name, AutomaticTitle = true, Profiles = [SelectedProfile.Id] };
        var workspace = new WorkspaceView(state, settings, paths,ConnectBridgeSSH,inherited) { CommandRequested = DispatchCommand };
        workspace.Changed += WorkspaceChanged; workspace.TitleChanged += QueueTitleRefresh;
        var item = new TabViewItem { Header = workspace.Title, Tag = workspace, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch, IsClosable = true };
        AutomationProperties.SetName(item, workspace.Title); ConfigureTabMenu(item); tabs.TabItems.Add(item); tabs.SelectedItem = item; ScheduleSave();
    }
    int focusRequest;
    void FocusSelected()
    {
        var item=tabs.SelectedItem;int request=++focusRequest;
        root.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low,async()=>
        {
            // A page/flyout can disappear before the terminal is laid out again.
            for(int attempt=0;attempt<5;attempt++)
            {
                if(closing || dialogOpen || pickerVisible || shell.Page.Visibility==Visibility.Visible || request!=focusRequest || !ReferenceEquals(item,tabs.SelectedItem))return;
                if(CurrentWorkspace?.Active.TryFocusInput()==true)return;
                await Task.Delay(40);
            }
        });
    }
    void Split()
    {
        var pane=CurrentWorkspace?.Active;
        if(pane?.CatalogSource is{Managed:false} catalog)_ = OpenExternalCatalog(catalog,CurrentWorkspace);
        else if((pane?.RemoteFiles.Current?.Target??pane?.SourceRequest) is{Source:"openssh"} request)_ = OpenExternalRequest(request,CurrentWorkspace);
        else if(pane?.SSHHostAlias is string alias)_ = OpenSSH(alias,CurrentWorkspace);
        else CurrentWorkspace?.Add(settings.Terminal.InheritSplitDirectory?pane?.InheritedProfile(SelectedProfile)??SelectedProfile:SelectedProfile);FocusSelected();
    }
    bool DispatchCommand(string action)
    {
        if (dialogOpen || closing) return false;
        switch (action)
        {
            case "focusToolbar": shell.Create.Focus(FocusState.Keyboard); break;
            case "newTab": Run(() => NewTab()); break;
            case "split": Run(Split); break;
            case "closePane": _ = ClosePane(); break;
            case "nextTab": if (tabs.TabItems.Count > 0) tabs.SelectedIndex = (tabs.SelectedIndex + 1) % tabs.TabItems.Count; break;
            case "settings": _ = ShowSettings(); break;
            default: return false;
        }
        return true;
    }
    static byte Modifiers()
    {
        bool Down(VirtualKey k) => (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(k) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        return (byte)((Down(VirtualKey.Shift) ? 1 : 0) | (Down(VirtualKey.Control) ? 2 : 0) | (Down(VirtualKey.Menu) ? 4 : 0));
    }
    bool TryKey(VirtualKey key, byte mods)
    {
        string name = key == VirtualKey.Tab ? "TAB" : key.ToString().ToUpperInvariant();
        string? action = settings.Shortcuts.FirstOrDefault(p => KeyChord.Parse(p.Value) == new KeyChord(mods, name)).Key;
        return action != null && DispatchCommand(action);
    }
    void Run(Action action) { try { action(); } catch (Exception ex) { ShowError(ex.Message); paths.Log("operation-failed", new { type = ex.GetType().Name }); } }
    void ShowError(string text) { message.Title = T("提示", "Notice"); message.Message = text; message.Severity = InfoBarSeverity.Warning; message.IsOpen = true; }
    void ScheduleSave() { if (!initialized || closing || readOnly) return; saveTimer.Stop(); saveTimer.Start(); }
    AppSettings Capture()
    {
        if (!settings.RestoreWorkspace) return settings with { Workspaces = [], ActiveTab = 0 };
        var retained = Workspaces.Select(w => (Workspace: w, State: w.RestorableState)).Where(w => w.State != null).ToArray();
        return settings with
        {
            Workspaces = retained.Select(w => w.State!).ToArray(),
            ActiveTab = Math.Max(0, Array.FindIndex(retained, w => ReferenceEquals(w.Workspace, CurrentWorkspace)))
        };
    }
    bool SaveWorkspace()
    {
        if (readOnly || closing) return true;
        try { settings = Capture(); store.SaveRuntime(settings); return true; }
        catch (Exception ex) { ShowError(ex is SettingsChangedException?T("配置已在其他位置修改，请在设置窗口重新载入后再保存。","Settings changed elsewhere. Reload in the settings window before saving."):T("无法保存布局，请检查配置和目录权限。原文件保留。","Could not save the layout. Check the configuration and folder permissions. The original is retained.")); paths.Log("save-failed", new { type = ex.GetType().Name }); return false; }
    }
    async Task<bool> Confirm(string text)
    {
        if (dialogOpen) return false; dialogOpen = true;
        try { var dialog = new ContentDialog { XamlRoot = root.XamlRoot, Title = T("关闭终端", "Close terminal"), Content = text, PrimaryButtonText = T("结束并关闭", "End and close"), CloseButtonText = T("取消", "Cancel"), DefaultButton = ContentDialogButton.Close, RequestedTheme = root.RequestedTheme };ObserveBridgeDialog(dialog,"close");return await dialog.ShowAsync() == ContentDialogResult.Primary; }
        finally { dialogOpen = false; }
    }
    async Task ClosePane()
    {
        if (CurrentWorkspace is not { } workspace || dialogOpen) return;
        var pane=workspace.Active;
        if (workspace.Count == 1) { await CloseTab((TabViewItem)tabs.SelectedItem); return; }
        await CloseFilePanel();
        if (settings.Terminal.NeedsClose(pane.Running,pane.MayBeRunningCommand,FilesBusy) && !await Confirm(T("将结束当前窗格的会话并取消其文件任务，保留恢复记录。", "End this pane and cancel its file tasks, retaining recovery journals?"))) return;
        dialogOpen=true;try{if(pane.RemoteSSH is {} session)await RetireFileSessions([session]);Run(()=>workspace.ClosePane(pane));}
        finally{dialogOpen=false;FocusSelected();}
    }
    async Task CloseTab(TabViewItem item)
    {
        if (dialogOpen || item.Tag is not WorkspaceView workspace) return;
        if (tabs.TabItems.Count == 1) { await CloseWindow(); return; }
        await CloseFilePanel();
        if (settings.Terminal.NeedsClose(workspace.Running,workspace.Views.Any(p=>p.MayBeRunningCommand),FilesBusy) && !await Confirm(T("将结束此标签全部会话并取消其文件任务，保留恢复记录。", "End all sessions and file tasks in this tab, retaining recovery journals?"))) return;
        if (tabs.TabItems.Count == 1 && !SaveWorkspace())return;
        dialogOpen=true;
        try
        {
            await RetireFileSessions(workspace.Sessions);
            if(tabs.TabItems.Count==1){closeApproved=true;window.Close();return;}
            workspace.Dispose();tabs.TabItems.Remove(item);ScheduleSave();
        }
        finally{dialogOpen=false;FocusSelected();}
    }
    async Task CloseWindow()
    {
        if (closing) return;
        if(settingsWindow?.BlocksAppClose==true&&!await settingsWindow.RequestClose())return;
        if(vaultWindow?.BlocksAppClose==true){await vaultWindow.RequestClose();return;}
        if(closePage!=null){closePage();return;}
        if(dialogOpen)return;
        await CloseFilePanel();
        if (settings.Terminal.NeedsClose(Workspaces.Any(w=>w.Running),Workspaces.Any(w=>w.Views.Any(p=>p.MayBeRunningCommand)),FilesBusy) && !await Confirm(T("将结束所有会话并取消文件任务，保留恢复记录。下次启动恢复本地布局；SSH 需解锁后重新连接。", "End all sessions and cancel file tasks, retaining recovery journals? Local layout is restored next launch; unlock to reconnect SSH."))) return;
        if (!SaveWorkspace()) return;
        dialogOpen=true;try{await RetireFileSessions(fileBrowsers.Keys.Concat(retiringFiles.Keys).Concat(transferRegistry.Sessions).ToArray());}finally{dialogOpen=false;}
        if (pendingUpdate != null)
        {
            dialogOpen = true;
            try { await StartPendingUpdate(); }
            finally { dialogOpen = false; }
        }
        closeApproved = true; window.Close();
    }
    async Task Rename()
    {
        if (dialogOpen || CurrentWorkspace == null) return; var workspace = CurrentWorkspace; dialogOpen = true;
        try
        {
            var name = new TextBox { Text = workspace.Title, Header = T("标签名称（留空恢复自动）", "Tab name (empty restores automatic)"), MaxLength = 64 };
            var dialog = new ContentDialog { XamlRoot = root.XamlRoot, Title = T("重命名标签", "Rename tab"), Content = name, PrimaryButtonText = T("保存", "Save"), CloseButtonText = T("取消", "Cancel"), RequestedTheme = root.RequestedTheme };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary && !name.Text.Any(char.IsControl)) { workspace.Rename(name.Text); AutomationProperties.SetName((TabViewItem)tabs.SelectedItem,workspace.Title); UpdateTerminalChrome(); ScheduleSave(); }
        }
        finally { dialogOpen = false; CurrentWorkspace?.Active.FocusInput(); }
    }
    async Task Transcript()
    {
        if(CurrentWorkspace!=null)await ShowDocument(T("读取当前屏幕", "Read screen"),CurrentWorkspace.Active.Snapshot());
    }
}
