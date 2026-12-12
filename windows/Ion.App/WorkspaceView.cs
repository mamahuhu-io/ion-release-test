using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

sealed class WorkspaceView : Grid, IDisposable
{
    readonly List<TerminalView> panes = [];
    readonly Grid body = new() { ColumnSpacing = 0, RowSpacing = 0 };
    readonly AppPaths paths;
    readonly Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>>? bridgeConnect;
    AppSettings settings;
    readonly string fallbackTitle;
    string? manualTitle;
    public Guid TitleId { get; } = Guid.NewGuid();
    public bool AutomaticTitle => manualTitle == null;
    public SessionTitleContext TitleContext => Active.TitleContext;
    public string Title => manualTitle ?? TitleContext.Label();
    public string TitleDetails => TitleContext.Details;
    public event Action? TitleChanged;
    public void Rename(string? value) { manualTitle = string.IsNullOrWhiteSpace(value) ? null : value.Trim(); TitleChanged?.Invoke(); }
    public void RestoreAutomaticTitle() => Rename(null);
    public string Direction { get; private set; }
    public int ActivePane { get; private set; }
    public int Count => panes.Count;
    public TerminalView Active => panes[ActivePane];
    public bool IsRemote => panes.Any(p => p.IsRemote);
    internal IEnumerable<TerminalView> Views=>panes;
    public IEnumerable<SSHSession> Sessions => panes.Select(p=>p.RemoteSSH).OfType<SSHSession>();
    public bool Running => panes.Any(p => p.Running);
    public event Action? Changed;
    public Func<string, bool>? CommandRequested { get; set; }
    bool visible = true, disposed;
    public WorkspaceView(WorkspaceState state, AppSettings settings, AppPaths paths,Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>>? bridgeConnect=null,ShellProfile? initialProfile=null)
    {
        this.bridgeConnect=bridgeConnect;
        this.settings = settings; this.paths = paths; fallbackTitle = state.Title;
        bool automatic = state.AutomaticTitle ?? (state.Title == "Terminal" || state.Profiles.Any(id => settings.Profile(id).Name == state.Title));
        manualTitle = automatic ? null : state.Title; Direction = state.Direction;
        Children.Add(body);
        foreach (string id in state.Profiles) Add(initialProfile?.Id==id?initialProfile:settings.Profile(id), false);
        ActivePane = Math.Clamp(state.ActivePane, 0, panes.Count - 1); Layout();
    }
    public void Add(ShellProfile profile, bool notify = true)
    {
        if (panes.Count >= 4) throw new InvalidOperationException("At most four panes per tab.");
        var view = new TerminalView(profile, settings, paths,bridgeConnect:bridgeConnect);
        view.RemoteContextChanged+=()=>{if(!disposed){TitleChanged?.Invoke();Changed?.Invoke();}};
        view.TitleChanged += () => { if (!disposed) TitleChanged?.Invoke(); };
        view.CommandRequested = action => CommandRequested?.Invoke(action) == true;
        view.Activated += () => { int index = panes.IndexOf(view); if (index < 0 || disposed) return; ActivePane = index; UpdateBorders(); TitleChanged?.Invoke(); Changed?.Invoke(); };
        panes.Add(view); ActivePane = panes.Count - 1; if (notify) { Layout(); TitleChanged?.Invoke(); Changed?.Invoke(); }
    }
    public WorkspaceView(SSHHost host, SSHSession session, AppSettings settings, AppPaths paths,Func<Ion.Platform.SSHBridge.SSHBridgeTarget,CancellationToken,Task<SSHSession>>? bridgeConnect=null)
    {
        this.bridgeConnect=bridgeConnect;
        this.settings = settings; this.paths = paths; fallbackTitle = "SSH " + host.Connection.Alias; Direction = "columns"; Children.Add(body); AddRemote(host,session);
    }
    public void AddRemote(SSHHost host, SSHSession session)
    {
        ObjectDisposedException.ThrowIf(disposed,this);
        if (panes.Count >= 4) throw new InvalidOperationException("At most four panes per tab.");
        var view = new TerminalView(settings.Profile(settings.DefaultProfile),settings,paths,session,host.Connection.Alias,bridgeConnect);
        view.RemoteContextChanged+=()=>{if(!disposed){TitleChanged?.Invoke();Changed?.Invoke();}};
        view.TitleChanged += () => { if (!disposed) TitleChanged?.Invoke(); };
        view.CommandRequested = action => CommandRequested?.Invoke(action) == true;
        view.Activated += () => { int index = panes.IndexOf(view); if (index < 0 || disposed) return; ActivePane = index; UpdateBorders(); TitleChanged?.Invoke(); Changed?.Invoke(); };
        panes.Add(view); ActivePane=panes.Count-1; Layout(); TitleChanged?.Invoke(); Changed?.Invoke();
    }
    public void ToggleDirection() { Direction = Direction == "columns" ? "rows" : "columns"; Layout(); Changed?.Invoke(); }
    public void ClosePane()=>ClosePane(Active);
    public void ClosePane(TerminalView pane)
    {
        int index=panes.IndexOf(pane);if(panes.Count<=1||index<0)return;
        var selected=Active;panes.RemoveAt(index);pane.Dispose();ActivePane=ReferenceEquals(selected,pane)?Math.Min(index,panes.Count-1):panes.IndexOf(selected);Layout();TitleChanged?.Invoke();Changed?.Invoke();
    }
    void Layout()
    {
        foreach (Border old in body.Children) old.Child = null;
        body.Children.Clear(); body.ColumnDefinitions.Clear(); body.RowDefinitions.Clear();
        for (int i = 0; i < panes.Count; i++)
        {
            if (Direction == "columns") body.ColumnDefinitions.Add(new()); else body.RowDefinitions.Add(new());
            var border = new Border { Child = panes[i], BorderThickness = i==panes.Count-1?new Thickness(0):Direction=="columns"?new Thickness(0,0,1,0):new Thickness(0,0,0,1), Padding = new Thickness(0) };
            Grid.SetColumn(border, Direction == "columns" ? i : 0); Grid.SetRow(border, Direction == "rows" ? i : 0); body.Children.Add(border);
            AutomationProperties.SetName(panes[i], $"{i + 1}: {panes[i].DisplayName}");
        }
        UpdateBorders();
    }
    void UpdateBorders()
    {
        Background=body.Background=TerminalView.Brush(settings.Appearance.Background);
        for(int i=0;i<body.Children.Count;i++){((Border)body.Children[i]).BorderBrush=TerminalView.Brush(settings.Appearance.Colors.IsLight?0xb8bec8u:0x3b4353u);panes[i].SetPaneMarker(panes.Count>1 && i==ActivePane);}
    }
    internal Grid PaneLayout=>body;
    public void ApplySettings(AppSettings value) { foreach (var p in panes) p.ApplySettings(value); settings = value;UpdateBorders(); }
    public WorkspaceState State => new() { Title = manualTitle ?? fallbackTitle, Profiles = panes.Select(p => p.ProfileId).ToArray(), Direction = Direction, ActivePane = ActivePane, AutomaticTitle = AutomaticTitle };
    public WorkspaceState? RestorableState => State.LocalOnly(panes.Select(p => p.IsRemote).ToArray());
    public void SetActive(bool active) { visible = active; foreach (var p in panes) p.SetActive(active); }
    public void Dispose() { if (disposed) return; disposed = true; foreach (var p in panes) p.Dispose(); panes.Clear(); }
}
