using Ion.Platform;
using Microsoft.UI.Xaml.Controls;
namespace Ion.App;
public partial class App
{
    async Task CheckSessionTitles()
    {
        async Task Wait(Func<bool> check,string label)
        {
            var until=DateTime.UtcNow.AddSeconds(20);
            while(DateTime.UtcNow<until){if(check()){paths.Log("title-check",new{passed=true,label});return;}await Task.Delay(50);}
            throw new Exception("Session title acceptance: "+label);
        }
        var retained=(TabViewItem)tabs.SelectedItem;
        await Wait(()=>singleIdentity.Kind==SessionKind.PowerShell && singleIdentity.ActualWidth==34 && !singleIdentity.Busy,"single title has fixed type and idle slot");
        var initialX=shell.Caption.TransformToVisual(shell.Chrome).TransformPoint(new Windows.Foundation.Point()).X;
        CurrentWorkspace!.Active.SendCommand("Start-Sleep -Seconds 2");
        await Wait(()=>singleIdentity.Busy,"single title shows command activity");
        var initialFrame=singleIdentity.ActivityFrame;await Task.Delay(180);
        if(singleIdentity.ActivityFrame==initialFrame || Math.Abs(shell.Caption.TransformToVisual(shell.Chrome).TransformPoint(new Windows.Foundation.Point()).X-initialX)>.5)throw new Exception("Single title animation stalled or moved layout");
        await Wait(()=>!singleIdentity.Busy && !activityTimer.IsEnabled,"idle shell does not animate");
        NewTab(new(){Title="PowerShell",AutomaticTitle=true,Profiles=["powershell"]});
        var workspace=CurrentWorkspace!;var tab=(TabViewItem)tabs.SelectedItem;var pane=workspace.Active;
        await Wait(()=>pane.Rendered && pane.TitleMetadata.Integrated && workspace.Title=="~","session-only PowerShell integration starts");
        pane.SendCommand("Set-Location C:\\");
        await Wait(()=>workspace.Title==@"C:\","directory root updates tab");
        await Wait(()=>((SessionTabHeader)tab.Header).Children.OfType<Microsoft.UI.Xaml.Controls.TextBlock>().Single().Text==workspace.Title && window.Title=="Ion — "+workspace.Title,"visible tab and system window title agree");
        pane.SendCommand("Start-Sleep -Seconds 2");
        await Wait(()=>workspace.Title.Contains(" · Start-Sleep") && ((SessionTabHeader)tab.Header).Identity is {Kind:SessionKind.PowerShell,Busy:true},"running program and type appear independently");
        var identity=((SessionTabHeader)tab.Header).Identity;string firstFrame=identity.ActivityFrame;await Task.Delay(180);
        if(identity.ActivityFrame==firstFrame || identity.ActualWidth!=34)throw new Exception("Tab animation stalled or changed its fixed slot");
        await Wait(()=>workspace.Title==@"C:\","command finish removes program");
        workspace.Rename("Pinned task");pane.SendCommand("Start-Sleep -Seconds 2");
        await Wait(()=>identity.Busy && workspace.Title=="Pinned task","manual title retains execution indicator");
        await Wait(()=>!identity.Busy,"manual title command finishes");pane.SendCommand("Set-Location $env:TEMP");
        await Wait(()=>pane.TitleContext.Path?.Replace('/','\\').TrimEnd('\\')==System.IO.Path.GetTempPath().TrimEnd('\\'),"directory changes under manual title");
        if(workspace.Title!="Pinned task" || workspace.State.AutomaticTitle!=false)throw new Exception("Manual title overridden");
        workspace.RestoreAutomaticTitle();
        await Wait(()=>workspace.Title=="Temp","restore automatic title uses current directory");
        pane.SendCommand("Start-Sleep -Seconds 3");tabs.SelectedItem=retained;
        await Wait(()=>workspace.Title.Contains(" · Start-Sleep") && identity.Busy,"hidden tab metadata and indicator continue while rendering pauses");
        await Wait(()=>workspace.Title=="Temp" && !identity.Busy,"hidden tab returns to idle title and stops animation");
        if(pane.RefreshTimerRunning)throw new Exception("Hidden render timer restarted");
        tabs.SelectedItem=tab;workspace.Add(settings.Profile("powershell"));var split=workspace.Active;
        await Wait(()=>split.Rendered && split.TitleMetadata.Integrated,"split integration starts");
        split.SendCommand("Set-Location C:\\Windows");await Wait(()=>workspace.Title=="Windows","focused split drives title");
        pane.TryFocusInput();await Wait(()=>ReferenceEquals(workspace.Active,pane) && workspace.Title=="Temp","focus restores peer title");
        pane.SendCommand("Set-Location HKLM:\\");
        await Wait(()=>pane.TitleMetadata.Pwd=="" && workspace.Title=="PowerShell","non-filesystem provider clears stale directory");
        pane.SendCommand("Set-Location C:\\");await Wait(()=>workspace.Title==@"C:\","filesystem directory resumes after provider");
        if(workspace.State.Title!="PowerShell" || workspace.State.AutomaticTitle!=true)throw new Exception("Transient title was persisted");
        // Close only this test-owned workspace; retain every pre-existing surface.
        workspace.Dispose();tabs.TabItems.Remove(tab);tabs.SelectedItem=retained;UpdateTerminalChrome();
        NewTab(new(){Title="cmd",AutomaticTitle=true,Profiles=["cmd"]});workspace=CurrentWorkspace!;tab=(TabViewItem)tabs.SelectedItem;pane=workspace.Active;
        await Wait(()=>pane.Rendered && pane.TitleMetadata.Pwd.Length>0 && ((SessionTabHeader)tab.Header).Identity.Kind==SessionKind.CommandPrompt,"cmd type and current-directory integration ready");
        pane.SendCommand("cd /d C:\\Windows");await Wait(()=>workspace.Title=="Windows","cmd cd updates directory title");
        string special=System.IO.Path.Combine(paths.Data,"目录 & % !");System.IO.Directory.CreateDirectory(special);
        pane.SendCommand("cd /d \""+special+"\"");await Wait(()=>pane.TitleContext.Path==special && workspace.Title=="目录 & % !","cmd directory with Unicode and metacharacters stays literal");
        pane.SendCommand("echo CMD_LITERAL_OK > redirected.txt");await Wait(()=>System.IO.File.Exists(System.IO.Path.Combine(special,"redirected.txt")),"cmd redirection still works");
        if(!System.IO.File.ReadAllText(System.IO.Path.Combine(special,"redirected.txt")).Contains("CMD_LITERAL_OK"))throw new Exception("Cmd redirection damaged");
        pane.SendCommand("echo CMD_PIPE_CHECK | findstr CMD_PIPE_CHECK");await Wait(()=>pane.Snapshot().Split(Environment.NewLine).Contains("CMD_PIPE_CHECK"),"cmd pipeline still works");
        pane.SendCommand("title ION_OSC_TITLE_PROBE");await Wait(()=>pane.TitleMetadata.Title.Contains("ION_OSC_TITLE_PROBE"),"cmd application title remains available as fallback metadata");
        if(((SessionTabHeader)tab.Header).Identity.Busy || pane.Activity.Running)throw new Exception("Cmd fabricated command activity");
        workspace.Add(settings.Profile("powershell"));var other=workspace.Active;
        await Wait(()=>other.Rendered && other.TitleMetadata.Integrated && ((SessionTabHeader)tab.Header).Identity.Kind==SessionKind.PowerShell,"mixed split follows PowerShell identity");
        pane.TryFocusInput();await Wait(()=>ReferenceEquals(workspace.Active,pane) && ((SessionTabHeader)tab.Header).Identity.Kind==SessionKind.CommandPrompt,"mixed split restores cmd identity");
        other.TryFocusInput();other.SendCommand("Start-Sleep -Seconds 30");await Wait(()=>((SessionTabHeader)tab.Header).Identity.Busy,"closing probe starts activity");
        workspace.Dispose();tabs.TabItems.Remove(tab);tabs.SelectedItem=retained;UpdateTerminalChrome();
        await Wait(()=>!activityTimer.IsEnabled && !singleIdentity.Busy,"closing executing workspace releases animation");
        paths.Log("identity-acceptance",new{passed=true});
        paths.Log("title-acceptance",new{passed=true});
    }
}
