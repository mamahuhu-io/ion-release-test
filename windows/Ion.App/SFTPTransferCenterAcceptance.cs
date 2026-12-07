using Ion.Platform;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;

namespace Ion.App;

public partial class App
{
    [DllImport("user32.dll",EntryPoint="SendMessageW",ExactSpelling=true)]static extern nint SendCaptionTestMessage(nint handle,uint message,nuint wParam,nint lParam);

    async Task TransferCenterAcceptance()
    {
        SSHSession? session=null;SFTPTransfer? active=null;
        try
        {
            await Task.Delay(500);int checks=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;paths.Log("ux2a-check",new{label});}
            ShowTransfers();await Task.Delay(120);
            Check(Find<ComboBox>((DependencyObject)transferCenter!.NativeWindow.Content).Any(c=>c.Items.Count==1&&c.SelectedIndex==0),"empty transfer window initializes explicit all-connections scope");
            using var cancelled=new CancellationTokenSource();cancelled.Cancel();
            session=new([new SSHHost{Connection=new(){Alias="PUBLIC-synthetic",Hostname="127.0.0.1",Port=1,User="fixture"}}],(_,_)=>throw new Exception("No authentication"),(_,_)=>throw new Exception("No authentication"),cancelled.Token);
            var queue=transferRegistry.GetQueue(session,paths.Data);
            // Synthetic active task: only metadata, never an SSH or file operation.
            active=new SFTPTransfer(CancellationToken.None,true,Path.Combine(paths.Data,"PUBLIC.txt"),"/PUBLIC.txt");queue.Track(active,"PUBLIC synthetic file");
            ShowTransfers(session);var center=transferCenter!;var native=center.NativeWindow;await Task.Delay(700);
            Check(center.Visible&&center.RowCount==1,"independent native transfer window renders one registered task");
            async Task Until(Func<bool> ready,string label){var end=DateTime.UtcNow.AddSeconds(10);while(DateTime.UtcNow<end){if(ready())return;await Task.Delay(40);}throw new Exception(label);}
            var tree=(DependencyObject)native.Content;
            Check(native.ExtendsContentIntoTitleBar&&Find<TitleBar>(tree).Count()==1,"transfer window uses unified custom title bar with native caption buttons");
            var initial=native.AppWindow.Size;double scale=((FrameworkElement)native.Content).XamlRoot.RasterizationScale;
            var area=Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(native.AppWindow.Id,Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;
            Check(Math.Abs(initial.Width-Math.Min((int)Math.Round(880*scale),area.Width-48))<=4&&Math.Abs(initial.Height-Math.Min((int)Math.Round(620*scale),area.Height-48))<=4,"initial transfer window dimensions are DPI-scaled and fit the work area");
            Check(native.AppWindow.Position.X>=area.X&&native.AppWindow.Position.Y>=area.Y&&native.AppWindow.Position.X+initial.Width<=area.X+area.Width&&native.AppWindow.Position.Y+initial.Height<=area.Y+area.Height,"initial transfer window stays within the current monitor");
            Check(!Find<TextBox>(tree).Any(t=>t.Header as string is "任务详情" or "Task details"),"no permanent task detail editor occupies the list");
            var disclosure=Find<Expander>(tree).Single();Check(!disclosure.IsExpanded,"file details start collapsed");disclosure.IsExpanded=true;await Task.Delay(80);
            Check(Find<TextBlock>(disclosure).Any(t=>t.IsTextSelectionEnabled&&t.Text.Contains("PUBLIC.txt")),"inline file details preserve selectable full paths");disclosure.IsExpanded=false;
            var original=settings;
            foreach(bool light in new[]{true,false})
            {
                var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});
                Check(((FrameworkElement)native.Content).RequestedTheme==(light?ElementTheme.Light:ElementTheme.Dark)&&native.AppWindow.TitleBar.ButtonBackgroundColor==TerminalView.Brush(theme.Background).Color,"transfer content and caption buttons follow "+(light?"light":"dark")+" terminal theme");
            }
            ApplyAndSave(original);
            native.AppWindow.Resize(new(120,120));await Until(()=>native.AppWindow.Size.Width>=Math.Min((int)Math.Round(640*scale),area.Width)&&native.AppWindow.Size.Height>=Math.Min((int)Math.Round(420*scale),area.Height),"minimum transfer window size");Check(true,"small resize respects DPI-aware minimum size");native.AppWindow.Resize(initial);
            var retainedBounds=new Windows.Graphics.RectInt32(native.AppWindow.Position.X,native.AppWindow.Position.Y,native.AppWindow.Size.Width,native.AppWindow.Size.Height);
            Check(session.FileEndpointLabel=="PUBLIC-synthetic · fixture@127.0.0.1:1","connection labels retain identity without diagnostic quotes");
            int hoverResets=center.CaptionHoverResetCount;Check(hoverResets>0,"first hidden-window activation clears native caption hover");
            Guid? pinned=center.ScopeId;Check(pinned==transferRegistry.ConnectionId(session),"panel entry captures concrete connection identity");
            center.Hide();Check(!center.Visible&&!active.Result.IsCompleted,"hiding transfer window does not cancel active task");
            ShowTransfers(session);Check(ReferenceEquals(native,center.NativeWindow)&&center.ScopeId==pinned,"reopening reuses the window and original session scope");
            Check(native.AppWindow.Position.X==retainedBounds.X&&native.AppWindow.Position.Y==retainedBounds.Y&&native.AppWindow.Size.Width==retainedBounds.Width&&native.AppWindow.Size.Height==retainedBounds.Height,"reopening preserves user window bounds");
            Check(center.CaptionHoverResetCount==hoverResets+1,"hidden restore resets caption hover before reusing the same window");
            int visibleResets=center.CaptionHoverResetCount;ShowTransfers(session);Check(center.CaptionHoverResetCount==visibleResets,"already visible activation leaves real pointer hover untouched");
            nint handle=WinRT.Interop.WindowNative.GetWindowHandle(native);
            // Exercise the native caption-hover/SC_CLOSE path only on this isolated
            // test window. No global input or pointer movement is generated.
            SendCaptionTestMessage(handle,0x00A0,20,0);SendCaptionTestMessage(handle,0x0112,0xF060,0);
            await Until(()=>!center.Visible,"caption close hides transfer window");ShowTransfers(session);
            Check(center.CaptionHoverResetCount==visibleResets+1&&ReferenceEquals(native,center.NativeWindow)&&!active.Result.IsCompleted,"caption-close reopen repairs hover without replacing the window or cancelling work");
            ShowTransfers();Check(center.ScopeId==null,"top menu entry explicitly selects all connections");
            Check(center.HasRenderedRows(),"WinUI runtime row template renders task text");
            static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
            var recovery=Find<Button>((DependencyObject)native.Content).Single(b=>b.Content as string==UILanguage.L("恢复未完成传输…","Recover unfinished transfers…"));
            ((IInvokeProvider)new ButtonAutomationPeer(recovery).GetPattern(PatternInterface.Invoke)).Invoke();await Task.Delay(80);center.Refresh();
            Check(Find<TextBlock>((DependencyObject)native.Content).Any(t=>t.Text.Contains("请先重新连接同一主机")||t.Text.Contains("Reconnect the same host")),"recovery action feedback survives periodic snapshot refresh");
            active.Update(active.Progress with{Phase="Completed"});active.Completion.TrySetResult(active.Progress);active.End();await transferRegistry.RetireAsync(session);center.Refresh();
            Check(center.RowCount==1&&transferRegistry.Sessions.Length==0,"ended connection remains visible without queue ownership");
            if(Environment.GetCommandLineArgs().Contains("--caption-hover-preview"))
            {
                var controller=new StackPanel{Spacing=12,Margin=new Thickness(24)};var show=new Button{Content="Show transfer window"};show.Click+=(_,_)=>center.Show(pinned);controller.Children.Add(show);
                foreach(bool light in new[]{true,false}){var button=new Button{Content=light?"Light theme":"Dark theme"};button.Click+=(_,_)=>{var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});};controller.Children.Add(button);}
                shell.ContentHost.Content=controller;shell.Page.Visibility=Visibility.Visible;shell.TerminalHost.Visibility=Visibility.Collapsed;
                paths.Log("caption-hover-preview-ready",new{checks,hoverResets=center.CaptionHoverResetCount});await Task.Delay(TimeSpan.FromMinutes(5));
            }
            transferRegistry.ClearCompleted();center.Refresh();Check(center.RowCount==0,"clear completed removes display history");
            center.ClosePermanently();transferCenter=null;session.Dispose();await session.Completion;paths.Log("ux2a-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex)
        {paths.Log("ux2a-acceptance",new{passed=false,error=ex.ToString()});if(active!=null){active.Update(active.Progress with{Phase="Completed"});active.Completion.TrySetResult(active.Progress);active.End();}transferCenter?.ClosePermanently();await transferRegistry.DisposeAsync();session?.Dispose();if(session!=null)await session.Completion;closeApproved=true;window.Close();}
    }
}
