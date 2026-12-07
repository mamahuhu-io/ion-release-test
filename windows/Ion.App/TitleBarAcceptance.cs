using Microsoft.UI.Xaml;
using Microsoft.UI.Windowing;
using Windows.Foundation;
using Windows.Graphics;
namespace Ion.App;

public partial class App
{
    async Task CheckTitleBar(bool windowModes)
    {
        async Task Check(string state)
        {
            var until=DateTime.UtcNow.AddSeconds(15);
            while(DateTime.UtcNow<until)
            {
                if(titleBarLayout?.Synchronize()==true && shell.Chrome.XamlRoot is { } xaml)
                {
                    var more=shell.More.TransformToVisual(shell.Chrome).TransformBounds(new Rect(0,0,shell.More.ActualWidth,shell.More.ActualHeight));
                    double captionStart=shell.Chrome.ActualWidth-window.AppWindow.TitleBar.RightInset/xaml.RasterizationScale;
                    double gap=captionStart-more.Right;
                    double bodyTop=shell.ContentBody.TransformToVisual(shell.Root).TransformPoint(new Point()).Y;
                    double chromeBottom=shell.Chrome.TransformToVisual(shell.Root).TransformPoint(new Point(0,shell.Chrome.ActualHeight)).Y;
                    if(!message.IsOpen && (message.Visibility!=Visibility.Collapsed || Math.Abs(bodyTop-chromeBottom)>.5)){await Task.Delay(100);continue;}
                    double systemCenter=window.AppWindow.TitleBar.Height/xaml.RasterizationScale/2;
                    var controls=new FrameworkElement[]{shell.Create,shell.New,shell.Files,shell.More,tabs.Visibility==Visibility.Visible?tabs:shell.Caption};
                    double centerError=controls.Max(c=>{var bounds=c.TransformToVisual(shell.Chrome).TransformBounds(new Rect(0,0,c.ActualWidth,c.ActualHeight));return Math.Abs(bounds.Y+bounds.Height/2-systemCenter);});
                    if(gap>=6 && gap<=16 && centerError<=1 && more.Left>0 && shell.Create.ActualWidth>=32)
                    {paths.Log("titlebar-check",new{passed=true,state,scale=xaml.RasterizationScale,gap,systemCenter,centerError,captionStart,actionsRight=more.Right,notificationGap=bodyTop-chromeBottom,width=shell.Chrome.ActualWidth});return;}
                }
                await Task.Delay(100);
            }
            throw new Exception("Title bar geometry failed: "+state);
        }
        await Check(tabs.TabItems.Count==1?"single-tab":"multiple-tabs");
        if(windowModes)
        {
            message.Title="U5 notification layout check";message.IsOpen=true;
            var until=DateTime.UtcNow.AddSeconds(10);
            while(DateTime.UtcNow<until && (message.Visibility!=Visibility.Visible || shell.ContentBody.TransformToVisual(shell.Root).TransformPoint(new Point()).Y<=shell.Chrome.ActualHeight))await Task.Delay(100);
            if(message.Visibility!=Visibility.Visible || shell.ContentBody.TransformToVisual(shell.Root).TransformPoint(new Point()).Y<=shell.Chrome.ActualHeight)throw new Exception("Notification does not expand");
            message.IsOpen=false;await Check("notification-closed-zero-gap");message.Title="";
        }
        if(windowModes && window.AppWindow.Presenter is OverlappedPresenter presenter)
        {
            var size=window.AppWindow.Size;
            presenter.Maximize();await Task.Delay(200);await Check("maximized");
            presenter.Restore();await Task.Delay(200);await Check("restored");
            window.AppWindow.Resize(new SizeInt32(1280,900));await Task.Delay(200);await Check("compact-window");
            window.AppWindow.Resize(size);await Task.Delay(200);await Check("original-size");
        }
    }
}
