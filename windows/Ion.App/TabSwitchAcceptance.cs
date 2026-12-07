using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using ShapePath=Microsoft.UI.Xaml.Shapes.Path;
namespace Ion.App;
public partial class App
{
    async Task CheckTabSwitching()
    {
        async Task Wait(Func<bool> predicate,string label)
        {var until=DateTime.UtcNow.AddSeconds(15);while(DateTime.UtcNow<until){if(predicate())return;await Task.Delay(100);}throw new Exception("Tab switching: "+label);}
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {if(node is T match)yield return match;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var c in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return c;}
        var firstTab=(TabViewItem)tabs.SelectedItem;var first=CurrentWorkspace!;var firstPane=first.Active;var original=settings;
        firstPane.SendCommand("echo TAB_SWITCH_RETAINED");await Wait(()=>firstPane.Snapshot().Split(Environment.NewLine).Contains("TAB_SWITCH_RETAINED"),"original output ready");
        NewTab(new(){Title="Tab switch probe",Profiles=["cmd"]});var secondTab=(TabViewItem)tabs.SelectedItem;var second=CurrentWorkspace!;var secondPane=second.Active;
        await Wait(()=>secondPane.Rendered,"new tab first frame");secondPane.SendCommand("echo TAB_SWITCH_SECOND");await Wait(()=>secondPane.Snapshot().Split(Environment.NewLine).Contains("TAB_SWITCH_SECOND"),"second output ready");
        var panes=Workspaces.SelectMany(w=>w.PaneLayout.Children.Cast<Border>().Select(b=>(TerminalView)b.Child)).ToArray();
        var counts=panes.ToDictionary(p=>p,p=>p.GraphicsRecreations);
        int total=0;
        foreach(bool light in new[]{false,true})
        {
            var theme=TerminalThemes.All.First(t=>t.IsLight==light);
            ApplyAndSave(Capture() with{Appearance=settings.Appearance with{TerminalThemeId=theme.Id}});
            tabs.SelectedItem=secondTab;await Wait(()=>secondPane.InputFocused,"hover probe focus");
            var inactive=Find<Grid>(firstTab).Single(g=>g.Name=="TabContainer");
            var normal=((LinearGradientBrush)inactive.Background).GradientStops[0].Color;
            if(!VisualStateManager.GoToState(firstTab,"PointerOver",false))throw new Exception("Inactive hover state missing");
            if(inactive.Background is not LinearGradientBrush hovered || hovered.GradientStops[0].Color==normal || hovered.GradientStops[0].Color==((SessionTabHeader)secondTab.Header).Fill)throw new Exception("Hover does not distinguish normal and selected fill");
            VisualStateManager.GoToState(firstTab,"Normal",false);
            if(!VisualStateManager.GoToState(secondTab,"PointerOverSelected",false))throw new Exception("Selected hover state missing");
            var activeContainer=Find<Grid>(secondTab).Single(g=>g.Name=="TabContainer");
            if(!ReferenceEquals(activeContainer.Background,((SessionTabHeader)secondTab.Header).FillBrush) || ((LinearGradientBrush)activeContainer.BorderBrush).GradientStops[0].Color.A!=255)throw new Exception("Hover hides selected appearance");
            VisualStateManager.GoToState(secondTab,"Selected",false);
            for(int i=0;i<20;i++)
            {
                tabs.SelectedItem=i%2==0?firstTab:secondTab;var selected=CurrentWorkspace!;
                await Wait(()=>selected.Active.InputFocused,"selected terminal focus");await Task.Delay(40);
                if(!ReferenceEquals(selected.Parent,shell.TerminalHost) || shell.TerminalHost.Children.OfType<WorkspaceView>().Count(w=>w.Visibility==Visibility.Visible)!=1)throw new Exception("Workspace attachment/visibility changed");
                foreach(TabViewItem tab in tabs.TabItems)
                {
                    if(tab.Header is not SessionTabHeader header || header.Selected!=ReferenceEquals(tab,tabs.SelectedItem))throw new Exception("Tab appearance does not match selection");
                    var container=Find<Grid>(tab).Single(g=>g.Name=="TabContainer");
                    if(!ReferenceEquals(container.Background,header.FillBrush) || !ReferenceEquals(container.BorderBrush,header.OutlineBrush) || container.BorderThickness!=new Thickness(1))throw new Exception("Whole tab template fill/border does not match selection");
                    if(header.Selected && (header.Outline.A!=255 || header.Fill==TerminalView.Brush(theme.Background).Color))throw new Exception("Selected tab has no visible fill or outline");
                    if(header.Selected && (header.EndColor!=TerminalView.Brush(theme.Background).Color || !header.CurvesPainted || ((LinearGradientBrush)header.OutlineBrush).GradientStops[^1].Color.A!=0))throw new Exception("Selected gradient/corner does not fade into terminal");
                    if(header.Selected)
                    {
                        var arcs=Find<ShapePath>(tab).Where(p=>p.Name is "LeftRadiusRenderArc" or "RightRadiusRenderArc").ToArray();
                        if(arcs.Length!=2 || arcs.Any(p=>p.Visibility!=Visibility.Visible || p.Fill is not LinearGradientBrush paint || paint.GradientStops[0].Color.A==0 || paint.GradientStops[^1].Color.A!=0))throw new Exception("Selected curves have no fading contour");
                    }
                    if(!header.Selected && (((LinearGradientBrush)header.FillBrush).GradientStops.Any(s=>s.Color!=TerminalView.Brush(theme.Background).Color) || header.Outline.A!=0))throw new Exception("Inactive tab has selected border");
                }
                if(panes.Any(p=>p.GraphicsRecreations!=counts[p]))throw new Exception("Ordinary tab switch recreated a renderer");
                if(firstPane.RefreshTimerRunning!=ReferenceEquals(selected,first) || secondPane.RefreshTimerRunning!=ReferenceEquals(selected,second))throw new Exception("Hidden terminal timer remains active");
                total++;
            }
        }
        if(!first.Running || !second.Running || !firstPane.Snapshot().Contains("TAB_SWITCH_RETAINED") || !secondPane.Snapshot().Contains("TAB_SWITCH_SECOND"))throw new Exception("Switching lost sessions or output");
        tabs.SelectedItem=firstTab;tabs.TabItems.Remove(secondTab);second.Dispose();ApplyAndSave(original);FocusSelected();
        await Wait(()=>firstPane.InputFocused && !shell.TerminalHost.Children.Contains(second),"closed tab releases mounted view");
        paths.Log("tab-switch-acceptance",new{passed=true,switches=total,rendererRecreations=0,hiddenTimersStopped=true,selectionBackgroundAndBorder=true,hoverStates=true,gradientAndCorners=true});
    }
}
