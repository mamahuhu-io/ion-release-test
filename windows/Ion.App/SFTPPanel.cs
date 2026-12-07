using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Ion.App;

public partial class App
{
    readonly SFTPTaskRegistry transferRegistry=new();
    readonly Dictionary<SSHSession,SFTPBrowserDialog> fileBrowsers=[];
    readonly Dictionary<SSHSession,Task> retiringFiles=[];
    SFTPBrowserDialog? visibleBrowser;
    bool filesPreferred;
    bool FilesBusy=>transferRegistry.Busy || fileBrowsers.Values.Any(b=>b.Busy) || retiringFiles.Values.Any(t=>!t.IsCompleted);
    Task ShowSFTP()
    {
        if(dialogOpen || closing)return Task.CompletedTask;
        if(visibleBrowser!=null){HideFiles();return Task.CompletedTask;}
        if(CurrentWorkspace?.Active.RemoteSSH is not {Running:true} session || !session.Ready.IsCompletedSuccessfully || retiringFiles.ContainsKey(session))
        {ShowError(T("文件面板需要已连接的 SSH 会话。","Files requires a connected SSH session."));return Task.CompletedTask;}
        filesPreferred=true;UpdateFilePanel();return Task.CompletedTask;
    }
    void HideFiles(){filesPreferred=false;UpdateFilePanel();FocusSelected();}
    Task CloseFilePanel(){HideFiles();return Task.CompletedTask;}
    void UpdateFilePanel()
    {
        // Recovery must be available for a newly connected SSH pane even before files are opened.
        foreach(var connected in Workspaces.SelectMany(w=>w.Sessions).Distinct().Where(s=>s.Running&&s.Ready.IsCompletedSuccessfully&&!retiringFiles.ContainsKey(s)))
            transferRegistry.GetQueue(connected,paths.Data);
        _ = PresentSFTPConflict();
        var session=CurrentWorkspace?.Active.RemoteSSH;
        shell.Files.IsEnabled=session is {Running:true} && session.Ready.IsCompletedSuccessfully && !retiringFiles.ContainsKey(session);
        SFTPBrowserDialog? next=null;
        if(filesPreferred && session is {Running:true} && session.Ready.IsCompletedSuccessfully && !retiringFiles.ContainsKey(session))
        {
            if(!fileBrowsers.TryGetValue(session,out next))
            {next=new(root.XamlRoot,root.RequestedTheme,session,paths.Data,WinRT.Interop.WindowNative.GetWindowHandle(window),transferRegistry.GetQueue(session,paths.Data),()=>ShowTransfers(session),FileDialogState,remote=>ShowDirectorySync(session,remote));fileBrowsers.Add(session,next);next.ApplyPreviewTheme(root,chromeBrushes);}
        }
        if(ReferenceEquals(next,visibleBrowser)){LayoutWorkbench();return;}
        visibleBrowser?.Hide();shell.FileSurface.Child=null;visibleBrowser=next;
        if(next!=null)
        {
            var panel=new Grid{Padding=new Thickness(12),RowSpacing=8};panel.RowDefinitions.Add(new(){Height=GridLength.Auto});panel.RowDefinitions.Add(new());
            var header=new Grid{ColumnSpacing=8};header.ColumnDefinitions.Add(new());header.ColumnDefinitions.Add(new(){Width=GridLength.Auto});
            var identity=new StackPanel{Spacing=4};identity.Children.Add(new TextBlock{Text=T("远程文件","Remote files"),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});
            var endpoint=new TextBlock{Text=session!.FileEndpointLabel,TextTrimming=TextTrimming.CharacterEllipsis,FontSize=12,IsTextSelectionEnabled=true};ToolTipService.SetToolTip(endpoint,session.FileEndpointLabel);identity.Children.Add(endpoint);header.Children.Add(identity);
            var close=new Button{Content="×"};AutomationProperties.SetName(close,T("隐藏文件面板（传输继续）","Hide files (transfers continue)"));Grid.SetColumn(close,1);header.Children.Add(close);close.Click+=(_,_)=>HideFiles();panel.Children.Add(header);
            var content=next.Attach();Grid.SetRow((FrameworkElement)content,1);panel.Children.Add(content);shell.FileSurface.Child=panel;
        }
        LayoutWorkbench();
    }
    void WorkspaceChanged(){ScheduleSave();UpdateFilePanel();_ = RetireClosedFiles();}
    async Task RetireClosedFiles()
    {try{await RetireFileSessions(fileBrowsers.Keys.Concat(transferRegistry.Sessions).Where(s=>!s.Running).ToArray());}catch(Exception ex){paths.Log("sftp-retire-failure",new{type=ex.GetType().Name});}}
    async Task RetireFileSessions(IEnumerable<SSHSession> sessions)
    {
        foreach(var session in sessions.Distinct().ToArray())
        {
            if(retiringFiles.TryGetValue(session,out var pending)){await pending;continue;}
            fileBrowsers.Remove(session,out var browser);
            if(browser!=null&&ReferenceEquals(browser,visibleBrowser)){browser.Hide();visibleBrowser=null;shell.FileSurface.Child=null;LayoutWorkbench();}
            async Task Stop(){if(browser!=null)await browser.StopAsync();await transferRegistry.RetireAsync(session);}
            var stop=Stop();retiringFiles.Add(session,stop);
            try{await stop;}finally{retiringFiles.Remove(session);}
        }
    }
    async Task DisconnectActive()
    {
        var pane=CurrentWorkspace?.Active;
        if(pane?.RemoteSSH is not {} session)return;
        if(fileBrowsers.TryGetValue(session,out var browser) && browser.Busy && !await Confirm(T("断开连接将取消此会话的文件任务，并保留恢复记录。","Disconnecting cancels this session's file tasks and retains recovery journals.")))return;
        dialogOpen=true;try{await RetireFileSessions([session]);pane.StopSSH(session);}finally{dialogOpen=false;UpdateFilePanel();FocusSelected();}
    }
}
