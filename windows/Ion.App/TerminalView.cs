using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Ion.NativeBridge;
using Ion.Platform;
using Frame = Ion.NativeBridge.Frame;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
namespace Ion.App;

sealed partial class TerminalView : Grid, IDisposable
{
    readonly Terminal terminal;
    readonly SSHSession? ssh;
    public Ion.Platform.SSHBridge.RemoteFileContext RemoteFiles {get;}=new();
    Ion.Platform.SSHBridge.SSHBridgeRegistration? sshBridge;
    readonly Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>>? bridgeConnect;
    public event Action? RemoteContextChanged;
    internal Ion.Platform.SSHBridge.SSHBridgeEndpoint PrepareSSHBridge(string helper,Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>> connect)
    {
        ObjectDisposedException.ThrowIf(disposed,this);
        if(ssh!=null)throw new InvalidOperationException("Only local terminals use the command-line bridge.");
        sshBridge??=new(RemoteFiles,helper,terminal.ContainsProcess,(target,token)=>ConnectWithNotice(target,token,connect));
        return sshBridge.Endpoint;
    }
    readonly string? sshAlias;
    byte[]? pendingSshInput;
    public bool IsRemote => ssh != null || RemoteFiles.Current!=null;
    public SSHSession? SSH => ssh;
    public SSHSession? RemoteSSH => RemoteFiles.Current?.Session??ssh;
    public void StopSSH(SSHSession? expected=null) {RemoteFiles.Disconnect(expected);if(expected==null||ReferenceEquals(expected,ssh))ssh?.Dispose();}
    public Ion.Platform.SSHBridge.SSHBridgeTarget? SourceRequest {get;set;}
    public SSHCatalogEntry? CatalogSource {get;set;}
    public string? SSHHostAlias => sshAlias??RemoteFiles.Current?.Target.Alias;
    public string DisplayName => SSHHostAlias is {} alias ? "SSH " + alias : profile.Name;
    readonly TypingPanel panel = new();
    readonly Border paneMarker=new(){Width=2,Height=16,IsHitTestVisible=false,Visibility=Visibility.Collapsed,Background=new SolidColorBrush(Microsoft.UI.Colors.SteelBlue)};
    readonly Canvas inputLayer = new() { IsHitTestVisible = true };
    readonly TextBox editor = new() { Opacity = .01, Width = 32, Height = 28, MinWidth = 0, MinHeight = 0, Padding = new Thickness(0), BorderThickness = new Thickness(0), FontSize = 16, FontFamily = new FontFamily("Consolas"), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Foreground = new SolidColorBrush(Microsoft.UI.Colors.White), IsSpellCheckEnabled = false, IsTextPredictionEnabled = false, AcceptsReturn = false };
    readonly TextBlock status = new() { FontSize = 11, TextWrapping=TextWrapping.Wrap,Text = UILanguage.L("正在打开本地会话…", "Opening local session…") };
    readonly DispatcherTimer metadataTimer = new() { Interval = TimeSpan.FromMilliseconds(200) };
    public event Action? TitleChanged;
    TerminalMetadata metadata = new();
    internal TerminalMetadata TitleMetadata => metadata;
    bool commandTrackingSeen;
    internal bool MayBeRunningCommand=>metadata.CommandRunning||!commandTrackingSeen;
    public SessionKind Kind => SessionIdentity.Kind(profile.Executable,IsRemote);
    public CommandIndicator Activity {get;} = new();
    public SessionTitleContext TitleContext => SessionTitleContext.FromReport(settings.Terminal.CommandTitles?metadata.Title:"", metadata.Pwd, settings.Terminal.CommandTitles?metadata.Job:"", settings.Terminal.CommandTitles && metadata.CommandRunning && Running, metadata.Integrated, profile.Directory, DisplayName, SSHHostAlias);
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(33) };
    readonly bool powershell;
    readonly ShellProfile profile;
    readonly AppPaths paths;
    AppSettings settings;
    TerminalThemeV1 colors;
    double cellWidth => settings.Appearance.CellWidth;
    double cellHeight => settings.Appearance.CellHeight;
    public event Action? Activated;
    public Func<string, bool>? CommandRequested { get; set; }
    public string ProfileId => profile.Id;
    public bool Rendered => frames > 0 && !faulted;
    public uint FrameCount => frames;
    public bool Running => started && !disposed && (ssh?.Running ?? (terminal.Poll().Running == 1));
    internal void SendCommand(string text) { terminal.Input(new { kind = "key", text }); terminal.Input(new { key = "enter" }); }
    internal void InterruptForAcceptance()=>terminal.Input(new { kind="key",key="key_c",text="c",mods=2 });
    internal void PasteCommandForAcceptance(string text) { terminal.Input(new { kind = "paste", text }); terminal.Input(new { key = "enter" }); }
    public string Snapshot() { var f = terminal.ReadFrame(); return string.Join(Environment.NewLine, Enumerable.Range(0, f.Rows).Select(y => string.Concat(f.Cells.Where(c => c.Y == y).Select(c => c.Text)).TrimEnd())); }
    internal bool InputFocused => editor.FocusState != FocusState.Unfocused;
    internal bool TryFocusInput() => editor.Focus(FocusState.Programmatic);
    public void FocusInput() => TryFocusInput();
    internal void HostActivation(bool active){if(disposed)return;dirty=true;if(!active)panel.Typing(false);}
    public void SetActive(bool active) { viewActive = active; if (!started || disposed) return; if (active && !faulted) { dirty = true; Guard(Refresh);timer.Start(); } else timer.Stop(); }
    public void ApplySettings(AppSettings value)
    {
        if (renderer != IntPtr.Zero) ConfigureTerminalFont(value.Appearance);
        string Local(string zh,string en)=>UILanguage.Legacy(zh,en,value.Language);
        AutomationProperties.SetName(editor,IsRemote?Local("SSH 终端输入","SSH terminal input"):powershell?Local("PowerShell 终端输入","PowerShell terminal input"):Local("cmd 终端输入","cmd terminal input"));
        colors=ToNative(value.Appearance.Colors);settings = value;RefreshConnectionNotice();paneMarker.Height=Math.Max(8,value.Appearance.CellHeight-4);SetBackground(value.Appearance.Background);status.Foreground=Brush(value.Appearance.Foreground); editor.FontFamily = new FontFamily(effectiveFont); editor.FontSize = value.Appearance.FontSize; editor.Height = Math.Max(28, cellHeight);
        terminal.Theme(colors);terminal.Cursor(value.Appearance.CursorStyle,false);if(!value.Terminal.HidePointerWhileTyping)panel.Typing(false);Activity.Update(value.Terminal.CommandTitles&&metadata.CommandRunning,Environment.TickCount64);TitleChanged?.Invoke();
        editor.Foreground = new SolidColorBrush(Brush(value.Appearance.Foreground).Color);
        if (started && renderer != IntPtr.Zero) Resize(); dirty = true;
    }
    readonly string sessionId = Guid.NewGuid().ToString("N");
    IntPtr renderer;
    bool disposed, started, composing, clearing, focused, faulted, dragging;
    bool viewActive = true;
    int selectStart = -1, selectEnd = -1, cols = 80, rows = 24, recoveries, faultRecoveries;
    uint frames, ticks;
    int mouseButton = 3;
    ulong lastRevision = 0;
    bool dirty = true;
    double maxFrameMs, totalFrameMs;
    Frame? frame, selectionFrame, selectionAnchorFrame;
    int selectionAnchor;
    readonly Queue<int> acceptanceFaults = new();
    readonly Stopwatch uptime = Stopwatch.StartNew();
    public TerminalView(ShellProfile profile, AppSettings settings, AppPaths paths, SSHSession? ssh = null, string? sshAlias = null,Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>>? bridgeConnect=null)
    {
        terminal=new(scrollbackBytes:settings.Terminal.ScrollbackMiB*1024*1024);
        this.ssh = ssh; this.sshAlias = sshAlias;
        this.bridgeConnect=bridgeConnect;
        RemoteFiles.Changed+=()=>DispatcherQueue.TryEnqueue(()=>{if(!disposed){TitleChanged?.Invoke();RemoteContextChanged?.Invoke();}});
        this.profile = profile; this.settings = settings; this.paths = paths; powershell = SessionIdentity.Kind(profile.Executable)==SessionKind.PowerShell;
        RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) }); RowDefinitions.Add(new() { Height = GridLength.Auto });
        Children.Add(panel); Grid.SetRow(status, 1); Children.Add(status);InitializeConnectionNotice();
        panel.Children.Add(inputLayer); inputLayer.Children.Add(editor);inputLayer.Children.Add(paneMarker);Canvas.SetLeft(paneMarker,1);Canvas.SetTop(paneMarker,Renderer.ContentInset);
        AutomationProperties.SetName(editor, ssh != null ? UILanguage.L("SSH 终端输入", "SSH terminal input") : powershell ? UILanguage.L("PowerShell 终端输入", "PowerShell terminal input") : UILanguage.L("cmd 终端输入", "cmd terminal input"));
        AutomationProperties.SetHelpText(editor, UILanguage.L("F6 移到工具栏。读取当前屏幕可选择或朗读终端文本。", "F6 moves to the toolbar. Read screen exposes selectable terminal text."));
        editor.TextCompositionStarted += (_, _) => { composing = true; editor.Opacity = 1; editor.Width = Math.Max(32, Math.Min(300, panel.ActualWidth - Canvas.GetLeft(editor) - Renderer.ContentInset)); Record("composition-start", new { }); };
        editor.TextCompositionEnded += (_, _) => { composing = false; DispatcherQueue.TryEnqueue(() => { if (!disposed) Guard(Commit); }); Record("composition-end", new { }); };
        editor.TextChanged += (_, _) => { if (!clearing && !composing) Guard(Commit); };
        editor.PreviewKeyDown += OnTerminalKeyDown;
        editor.GotFocus += (_, _) => { Activated?.Invoke(); focused = true; dirty = true; if (started) Guard(() => terminal.Input(new { kind = "focus", focused = true })); };
        editor.LostFocus += (_, _) => { panel.Typing(false);focused = false; dirty = true; if (started) Guard(() => terminal.Input(new { kind = "focus", focused = false })); };
        panel.PointerPressed += OnTerminalPointerPressed; panel.PointerMoved += OnTerminalPointerMoved; panel.PointerReleased += OnTerminalPointerReleased;
        panel.PointerCaptureLost += (_, _) => dragging = false;
        panel.PointerWheelChanged += (_, e) => Guard(() => { var p = e.GetCurrentPoint(panel); int delta = p.Properties.MouseWheelDelta; var xy = Coordinates(p.Position); if (!Shift() && terminal.Input(Mouse(p.Position, delta > 0 ? 64 : 65))) { e.Handled = true; return; } ClearSelection(); terminal.Scroll(delta > 0 ? -3 : 3); e.Handled = true; });
        panel.SizeChanged += (_, _) => { if (started) Guard(()=>{Resize();dirty=true;if(viewActive)Refresh();}); };
        panel.CompositionScaleChanged += (_, _) => { if (started) Guard(() => { Resize();dirty=true;if(viewActive)Refresh(); Record("dpi", new { scale = panel.CompositionScaleX }); }); };
        panel.Loaded += (_, _) => Guard(() =>
        {
            if (started) { Resize();dirty=true;if(viewActive && !faulted){Refresh();timer.Start();}return; }
            CreateGraphics(); ApplySettings(this.settings);
            if (ssh == null)
            {
                var environment=ShellIntegration.EnvironmentOverrides(profile);
                if(bridgeConnect!=null && ShellIntegration.CanBridge(profile))
                {
                    try
                    {
                        string helper=Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe");
                        environment=ShellIntegration.BridgeEnvironment(profile,PrepareSSHBridge(helper,bridgeConnect),helper);
                        if(Environment.GetCommandLineArgs().Contains("--ssh-experience-acceptance"))environment=new Dictionary<string,string>(environment){["ION_SSH_BRIDGE_TEST_HOME"]=Path.Combine(paths.Data,"external-home"),["ION_SSH_BRIDGE_TEST_SYSTEM"]=Path.Combine(paths.Data,"no-system-config")};
                    }
                    catch(Exception ex)when(ex is IOException or ArgumentException or System.ComponentModel.Win32Exception)
                    {Record("ssh-bridge-unavailable",new{type=ex.GetType().Name});}
                }
                terminal.Start(profile.Executable, ShellIntegration.Arguments(profile), profile.Directory, environment);
            }
            else terminal.External();
            started = true; metadataTimer.Start(); Resize(); if (viewActive) { Refresh();timer.Start(); } Record("started", new { powershell, width = panel.ActualWidth, height = panel.ActualHeight, architecture = RuntimeInformation.ProcessArchitecture.ToString(), compositionScale = panel.CompositionScaleX });
            if (Environment.GetCommandLineArgs().Contains("--acceptance") && !Environment.GetCommandLineArgs().Contains("--w2-acceptance")) _ = Acceptance();
        });
        panel.Unloaded += (_, _) => timer.Stop();
        AccessibleUI.Status(status,UILanguage.L("终端状态","Terminal status"));
        metadataTimer.Tick += (_, _) => { if (started && !disposed && !faulted) Guard(RefreshMetadata); };
        timer.Tick += (_, _) => { if (!disposed && !faulted) Guard(Refresh); };
    }
    uint? backgroundColor;
    internal static TerminalThemeV1 ToNative(TerminalTheme t)=>TerminalThemeV1.Create(t.Foreground,t.Background,t.CursorBackground,t.CursorForeground,t.SelectionBackground,t.SelectionForeground,t.Palette);
    internal Frame ThemeFrame()=>terminal.ReadFrame();
    internal static SolidColorBrush Brush(uint rgb)=>new(Color.FromArgb(255,(byte)(rgb>>16),(byte)(rgb>>8),(byte)rgb));
    void SetBackground(uint rgb){if(backgroundColor==rgb)return;backgroundColor=rgb;Background=Brush(rgb);}
    string? inputFeedback;long inputFeedbackUntil;
    void InputFeedback(string text){inputFeedback=text;inputFeedbackUntil=Environment.TickCount64+4000;SetStatus("");}
    void SetStatus(string text){if(text.Length==0&&inputFeedback!=null&&Environment.TickCount64<inputFeedbackUntil)text=inputFeedback;status.Text=text;status.Visibility=string.IsNullOrEmpty(text)?Visibility.Collapsed:Visibility.Visible;}
    internal void SetPaneMarker(bool visible)=>paneMarker.Visibility=visible?Visibility.Visible:Visibility.Collapsed;
    internal int GraphicsRecreations=>recoveries;
    internal bool RefreshTimerRunning=>timer.IsEnabled;
    internal bool PaneMarkerVisible=>paneMarker.Visibility==Visibility.Visible;
    internal SwapChainPanel RenderPanel=>panel;
    internal TextBlock Status=>status;
    internal (int Columns,int Rows) GridSize=>(cols,rows);
    internal (int X,int Y) CellAt(Point point)=>Coordinates(point);
    void Record(string kind, object data) => paths.Log("terminal-" + kind, new { sessionId, data });
    void Guard(Action action) { if (disposed) return; try { action(); } catch (Exception ex) { inputFeedback=null;SetStatus(UILanguage.L("错误：","Error: ")+ex.Message); faulted = true; timer.Stop(); Record("failure", new { type = ex.GetType().Name }); } }
    static void CheckGraphics(int hr) => Marshal.ThrowExceptionForHR(hr, new IntPtr(-1));
    string effectiveFont="Consolas";
    void ConfigureTerminalFont(Appearance appearance)
    {
        effectiveFont=Renderer.Fonts().Contains(appearance.FontFamily,StringComparer.OrdinalIgnoreCase)?appearance.FontFamily:"Consolas";
        int result=Renderer.Configure(renderer,effectiveFont,(float)appearance.FontSize,(float)appearance.CellWidth,(float)appearance.CellHeight,appearance.Foreground);
        if(result==unchecked((int)0x80070490)&&effectiveFont!="Consolas"){effectiveFont="Consolas";result=Renderer.Configure(renderer,effectiveFont,(float)appearance.FontSize,(float)appearance.CellWidth,(float)appearance.CellHeight,appearance.Foreground);}
        CheckGraphics(result);
    }
    void CreateGraphics() { var native = ((WinRT.IWinRTObject)panel).NativeObject; CheckGraphics(Renderer.Create(native.ThisPtr, out renderer)); ConfigureTerminalFont(settings.Appearance); }
    public void RecreateGraphics() => Guard(() => { Renderer.Destroy(renderer); renderer = IntPtr.Zero; CreateGraphics(); Resize(); dirty = true; faulted = false; recoveries++; if (viewActive) timer.Start(); Record("graphics-recreated", new { recoveries }); });
    void Resize()
    {
        if (panel.ActualWidth < 32 || panel.ActualHeight < 32) return;
        if (Math.Abs(panel.CompositionScaleX - panel.CompositionScaleY) > .001) throw new InvalidOperationException("Unequal composition scales");
        panel.Clip = new RectangleGeometry { Rect = new Rect(0, 0, panel.ActualWidth, panel.ActualHeight) };
        cols = Math.Clamp((int)((panel.ActualWidth - 2*Renderer.ContentInset) / cellWidth), 2, 300); rows = Math.Clamp((int)((panel.ActualHeight - 2*Renderer.ContentInset) / cellHeight), 2, 120);
        terminal.Resize((uint)cols, (uint)rows); ssh?.Resize(cols,rows); ClearSelection(); CheckGraphics(Renderer.Resize(renderer, (float)panel.ActualWidth, (float)panel.ActualHeight, panel.CompositionScaleX));
    }
    void DrainTransport()
    {
        if (ssh != null)
        {
            for (int i=0;i<16 && ssh.TryRead(out var bytes);i++) terminal.Feed(bytes);
            if (ssh.Running)
            {
                if (pendingSshInput != null && ssh.Send(pendingSshInput)) pendingSshInput = null;
                if (pendingSshInput == null) { var bytes = terminal.DrainOutput(); if (bytes.Length > 0 && !ssh.Send(bytes)) pendingSshInput = bytes; }
            }
        }
    }
    void RefreshMetadata()
    {
        DrainTransport();
        var next = terminal.Metadata();
        if(next.CommandRunning||next.Commands>0)commandTrackingSeen=true;
        ProcessHostEvents(next);
        if (!Running && next.CommandRunning) next = next with { CommandRunning=false, Job="", Title="" };
        Activity.Update(settings.Terminal.CommandTitles&&next.CommandRunning,Environment.TickCount64);
        if (metadata != next) { metadata = next; TitleChanged?.Invoke(); }
    }
    void Refresh()
    {
        if (renderer == IntPtr.Zero || panel.ActualWidth < 32 || panel.ActualHeight < 32) return;
        DrainTransport();
        var tick = Stopwatch.StartNew(); var state = ssh == null ? terminal.Poll() : new SessionState { Running = ssh.Running ? 1u : 0u, ExitCode = (uint)(ssh.ExitCode ?? 0) };
        string message = (ssh?.Running ?? (state.Running == 1)) ? "" : DisplayName+" · "+UILanguage.L("会话已结束","Session ended");
        if(state.IoError!=0)message+=" · IO "+state.IoError;
        if(ssh!=null){if(ssh.Failure is{} failure&&!ReferenceEquals(reportedConnectionFailure,failure)){reportedConnectionFailure=failure;ReportConnectionError(failure,SSHHostAlias??"");}if(!ssh.Ready.IsCompleted)message=UILanguage.L("正在连接 SSH…","Connecting SSH…");else if(ssh.Ready.IsCanceled)message=UILanguage.L("SSH 连接已取消。","SSH connection cancelled.");}
        SetStatus(message);
        ticks++; if (ticks % 150 == 0) { using var process = Process.GetCurrentProcess(); Record("performance", new { frames, elapsed = uptime.Elapsed.TotalSeconds, averageMs = frames == 0 ? 0 : totalFrameMs / frames, maxFrameMs, cpuSeconds = process.TotalProcessorTime.TotalSeconds, handles = process.HandleCount, workingSet = process.WorkingSet64 }); }
        bool blink=focused&&TerminalAlerts.WindowActive&&settings.Appearance.CursorBlink!="off"&&(settings.Appearance.CursorBlink=="on"||(frame?.CursorBlink??false));
        bool cursorOn=!blink||Environment.TickCount64-lastTyped<600||Environment.TickCount64/600%2==0;
        if(cursorOn!=lastCursorOn){lastCursorOn=cursorOn;dirty=true;}
        ulong revision = terminal.Revision(); if (revision == lastRevision && !dirty) return; lastRevision = revision; dirty = false; frame = selectionFrame ?? terminal.ReadFrame();SetBackground(frame.Background);
        try { if (acceptanceFaults.TryDequeue(out int injected)) throw new COMException("Controlled W1 graphics recovery probe", injected); Renderer.Draw(renderer, frame, selectStart, selectEnd, focused && TerminalAlerts.WindowActive && lastCursorOn && selectionFrame == null,colors); } catch (COMException ex) when (ex.HResult == unchecked((int)0x887a0005) || ex.HResult == unchecked((int)0x887a0007) || ex.HResult == unchecked((int)0x8899000c)) { Record("graphics-fault", new { hresult = ex.HResult, controlled = ex.Message == "Controlled W1 graphics recovery probe" }); if (++faultRecoveries > 3) throw; RecreateGraphics(); return; }
        faultRecoveries = 0;
        if (!composing) { Canvas.SetLeft(editor, Math.Clamp(Renderer.ContentInset + frame.CursorX * cellWidth, 0, Math.Max(0, panel.ActualWidth - 32))); Canvas.SetTop(editor, Math.Clamp(Renderer.ContentInset + frame.CursorY * cellHeight, 0, Math.Max(0, panel.ActualHeight - 28))); }
        frames++; maxFrameMs = Math.Max(maxFrameMs, tick.Elapsed.TotalMilliseconds); totalFrameMs += tick.Elapsed.TotalMilliseconds;

    }
    void Commit()
    {
        if (composing || clearing || !started) return;
        if (editor.Text.Length == 0) { editor.Opacity = .01; editor.Width = 32; return; }
        string value = editor.Text;
        if (value.Length > 8000) throw new InvalidOperationException("Input exceeds bounded queue");
        Typed();terminal.Input(new { kind = "key", text = value });
        clearing = true; editor.Text = ""; editor.Width = 32; editor.Opacity = .01; clearing = false; ClearSelection();
        Record("text-commit", new { characters = value.Length });
    }
    static bool Down(VirtualKey key) => (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) != 0;
    static bool Shift() => Down(VirtualKey.Shift);
    static byte Mods() => (byte)((Shift() ? 1 : 0) | (Down(VirtualKey.Control) ? 2 : 0) | (Down(VirtualKey.Menu) ? 4 : 0));
    async void OnTerminalKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (disposed || composing) return;
        try
        {
            if (e.Key == VirtualKey.F6 && CommandRequested?.Invoke("focusToolbar") == true) { e.Handled = true; return; }
            byte mods = Mods(); bool ctrl = (mods & 2) != 0, shift = (mods & 1) != 0;
            string keyName = e.Key == VirtualKey.Tab ? "TAB" : e.Key.ToString().ToUpperInvariant();
            string? action = settings.Shortcuts.FirstOrDefault(pair => KeyChord.Parse(pair.Value) == new KeyChord(mods, keyName)).Key;
            if (action != null && action is not "copy" and not "paste" && CommandRequested?.Invoke(action) == true) { e.Handled = true; return; }
            if (action == "copy") { e.Handled = true; Copy(); return; }
            if (action == "paste") { e.Handled=true;await PasteFromClipboard();return; }
            string? key = e.Key switch { VirtualKey.Enter => "enter", VirtualKey.Back => "backspace", VirtualKey.Tab => "tab", VirtualKey.Escape => "escape", VirtualKey.Up => "arrow_up", VirtualKey.Down => "arrow_down", VirtualKey.Left => "arrow_left", VirtualKey.Right => "arrow_right", VirtualKey.Home => "home", VirtualKey.End => "end", VirtualKey.Delete => "delete", VirtualKey.Insert => "insert", VirtualKey.PageUp => "page_up", VirtualKey.PageDown => "page_down", _ => null };
            if (e.Key >= VirtualKey.F1 && e.Key <= VirtualKey.F12) key = "f" + ((int)e.Key - (int)VirtualKey.F1 + 1);
            string textValue = "";
            if (ctrl && e.Key >= VirtualKey.A && e.Key <= VirtualKey.Z) { char c = (char)('a' + (int)e.Key - (int)VirtualKey.A); key = "key_" + c; textValue = c.ToString(); }
            if (key != null) { Typed();e.Handled = true; terminal.Input(new { kind = "key", key, text = textValue, mods }); ClearSelection(); }
        }
        catch (Exception ex) { Guard(() => throw ex); }
    }
    (int x, int y) Coordinates(Point p) => (Math.Clamp((int)((p.X - Renderer.ContentInset) / cellWidth), 0, cols - 1), Math.Clamp((int)((p.Y - Renderer.ContentInset) / cellHeight), 0, rows - 1));
    object Mouse(Point point, int button, bool release = false, bool motion = false) { var xy = Coordinates(point); return new { kind = "mouse", x = xy.x, y = xy.y, pixel_x = (int)Math.Clamp(point.X * panel.CompositionScaleX, 0, 65534), pixel_y = (int)Math.Clamp(point.Y * panel.CompositionScaleY, 0, 65534), button, release, motion, mods = Mods() }; }
    void OnTerminalPointerPressed(object sender, PointerRoutedEventArgs e) => Guard(() =>
    {
        editor.Focus(FocusState.Pointer); var p = e.GetCurrentPoint(panel); var xy = Coordinates(p.Position);
        mouseButton = p.Properties.IsRightButtonPressed ? 2 : p.Properties.IsMiddleButtonPressed ? 1 : 0;
        if (!Shift() && terminal.Input(Mouse(p.Position, mouseButton))) { e.Handled = true; return; }
        dirty = true; selectionAnchor = xy.y * cols + xy.x; selectionAnchorFrame = frame; selectStart = selectEnd = -1; selectionFrame = null; dragging = true; panel.CapturePointer(e.Pointer); e.Handled = true;
    });
    void OnTerminalPointerMoved(object sender, PointerRoutedEventArgs e) => Guard(() =>
    {
        panel.Typing(false);var p = e.GetCurrentPoint(panel); var xy = Coordinates(p.Position);
        if (dragging) { int index = xy.y * cols + xy.x; if (index != selectionAnchor || selectStart >= 0) { selectStart = selectionAnchor; selectEnd = index; selectionFrame = selectionAnchorFrame; dirty = true; } }
        else if (started && !Shift()) terminal.Input(Mouse(p.Position, p.Properties.IsLeftButtonPressed ? 0 : p.Properties.IsRightButtonPressed ? 2 : p.Properties.IsMiddleButtonPressed ? 1 : 3, motion: true));
    });
    void OnTerminalPointerReleased(object sender, PointerRoutedEventArgs e) => Guard(() => { var xy = Coordinates(e.GetCurrentPoint(panel).Position); if (dragging) { dragging = false; panel.ReleasePointerCapture(e.Pointer);if(settings.Terminal.CopyOnSelect&&selectStart>=0)Copy(); } else if (started && !Shift()) terminal.Input(Mouse(e.GetCurrentPoint(panel).Position, mouseButton, release: true)); });
    void ClearSelection() { selectStart = selectEnd = -1; selectionFrame = selectionAnchorFrame = null; dirty = true; }
    void Copy()
    {
        var selectedFrame = selectionFrame ?? frame;
        if (selectedFrame == null || selectStart < 0) return; int lo = Math.Min(selectStart, selectEnd), hi = Math.Max(selectStart, selectEnd); var text = new StringBuilder();
        for (int y = lo / selectedFrame.Cols; y <= hi / selectedFrame.Cols; y++) { var line = new StringBuilder(); foreach (var c in selectedFrame.Cells.Where(c => c.Y == y)) { int index = c.Y * selectedFrame.Cols + c.X; if (index + c.Width - 1 >= lo && index <= hi) line.Append(c.Text); } text.Append(line.ToString().TrimEnd()); if (y < hi / selectedFrame.Cols) text.AppendLine(); }
        var data = new DataPackage(); data.SetText(text.ToString()); Clipboard.SetContent(data); Clipboard.Flush(); Record("selection-copied", new { characters = text.Length });
    }
    async Task Acceptance()
    {
        try
        {
            await Task.Delay(2500); while (!viewActive && !disposed) await Task.Delay(100); if (disposed) return;
            terminal.Input(new { kind = "key", text = powershell ? "Write-Host 'ION_RENDER 中文 宽字符 😀 é'; Write-Host ([char]27 + '[31mRED' + [char]27 + '[0m')" : "echo ION_RENDER_ASCII" }); terminal.Input(new { key = "enter" });
            await Task.Delay(2000); while (!viewActive && !disposed) await Task.Delay(100); if (disposed) return;
            var f = terminal.ReadFrame(); bool text = f.Cells.Any(c => c.Text == "I"); bool cjk = f.Cells.Any(c => c.Text == "中" && c.Width == 2); bool emoji = f.Cells.Any(c => c.Text.Contains("😀") && c.Width == 2);
            bool passed = text && (!powershell || (cjk && emoji)); Record("render-acceptance", new { passed, text, cjk, emoji, powershell, cols = f.Cols, rows = f.Rows });
            if (!passed) throw new InvalidOperationException("Terminal fixture missing from rendered frame");
            RecreateGraphics();
            uint before = frames;
            foreach (uint code in new uint[] { 0x887a0005, 0x887a0007, 0x8899000c }) acceptanceFaults.Enqueue(unchecked((int)code));
            dirty = true;
            await Task.Delay(2500); while (!viewActive && !disposed) await Task.Delay(100); if (disposed) return;
            bool recovered = !faulted && acceptanceFaults.Count == 0 && frames > before && terminal.Poll().Running == 1;
            Record("graphics-recovery-acceptance", new { passed = recovered, controlled = true, recoveries, frames });
            if (!recovered) throw new InvalidOperationException("Controlled graphics recovery did not resume rendering and session");
        }
        catch (Exception ex) { Guard(() => throw ex); }
    }
    public void Dispose() { if (disposed) return; disposed = true; Activity.Update(false,Environment.TickCount64); timer.Stop(); metadataTimer.Stop(); sshBridge?.Dispose(); RemoteFiles.Dispose(); ssh?.Dispose(); pendingSshInput = null; panel.ReleaseCursor();terminal.Dispose(); Renderer.Destroy(renderer); renderer = IntPtr.Zero; Record("closed", new { frames, recoveries, averageMs = frames == 0 ? 0 : totalFrameMs / frames, maxFrameMs }); }
}
