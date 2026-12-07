using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;
using Ion.NativeBridge;
namespace Ion.App;

public partial class App
{
    async Task CheckTerminalLayout(WorkspaceView workspace,string stage)
    {
        var until=DateTime.UtcNow.AddSeconds(15);
        while(DateTime.UtcNow<until)
        {
            var terminal=workspace.Active;var panel=terminal.RenderPanel;
            if(terminal.Running && terminal.Status.Visibility==Visibility.Collapsed && panel.ActualHeight>0 && Math.Abs(panel.ActualHeight-terminal.ActualHeight)<.5 && Math.Abs(panel.ActualWidth-terminal.ActualWidth)<.5)
            {
                var borders=workspace.PaneLayout.Children.Cast<Border>().ToArray();
                for(int i=0;i<borders.Length;i++)
                {
                    var b=borders[i].BorderThickness;
                    if(((TerminalView)borders[i].Child).PaneMarkerVisible!=(workspace.Count>1 && i==workspace.ActivePane))throw new Exception("Active pane marker does not identify the target");
                    if(workspace.Count==1 && b!=new Thickness(0))throw new Exception("Single pane has an outer border");
                    if(workspace.Direction=="columns" && (b.Left!=0 || b.Top!=0 || b.Bottom!=0 || b.Right!=(i<borders.Length-1?1:0)))throw new Exception("Column split has an outer frame");
                    if(workspace.Direction=="rows" && (b.Left!=0 || b.Top!=0 || b.Right!=0 || b.Bottom!=(i<borders.Length-1?1:0)))throw new Exception("Row split has an outer frame");
                }
                var grid=terminal.GridSize;double inset=Renderer.ContentInset;
                var appearance=settings.Appearance;
                double extraX=panel.ActualWidth-2*inset-grid.Columns*appearance.CellWidth,extraY=panel.ActualHeight-2*inset-grid.Rows*appearance.CellHeight;
                if(extraX<-.1 || extraX>=appearance.CellWidth+.1 || extraY<-.1 || extraY>=appearance.CellHeight+.1)throw new Exception("Terminal grid clipped or unused full row retained");
                if(terminal.CellAt(new Point(inset+1.2*appearance.CellWidth,inset+1.2*appearance.CellHeight))!=(1,1))throw new Exception("Pointer grid does not match renderer inset");
                if(terminal.Background is not Microsoft.UI.Xaml.Media.SolidColorBrush)throw new Exception("No terminal edge background");
                paths.Log("u5b-check",new{passed=true,stage,panes=workspace.Count,direction=workspace.Direction,inset,panelWidth=panel.ActualWidth,panelHeight=panel.ActualHeight,extraX,extraY});return;
            }
            await Task.Delay(100);
        }
        throw new Exception("Terminal layout did not settle: "+stage);
    }
    async Task CheckEndedStatus()
    {
        var previous=tabs.SelectedItem;NewTab(new(){Title="U5b status",Profiles=["cmd"]});var workspace=CurrentWorkspace!;var tab=(Microsoft.UI.Xaml.Controls.TabViewItem)tabs.SelectedItem;
        var until=DateTime.UtcNow.AddSeconds(15);while(!workspace.Active.Rendered && DateTime.UtcNow<until)await Task.Delay(100);
        await CheckTerminalLayout(workspace,"before-shell-exit");workspace.Active.SendCommand("exit");
        until=DateTime.UtcNow.AddSeconds(15);
        while(DateTime.UtcNow<until)
        {
            var t=workspace.Active;
            if(!t.Running && t.Status.Visibility==Visibility.Visible && !string.IsNullOrEmpty(t.Status.Text) && t.ActualHeight-t.RenderPanel.ActualHeight>0)
            {paths.Log("u5b-check",new{passed=true,stage="ended-session-status-visible",statusHeight=t.Status.ActualHeight});tabs.SelectedItem=previous;tabs.TabItems.Remove(tab);workspace.Dispose();return;}
            await Task.Delay(100);
        }
        throw new Exception("Ended session lost its visible status");
    }
}
