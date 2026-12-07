using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Windowing;
using Windows.Graphics;
using static Ion.Platform.UILanguage;
namespace Ion.App;

// Reuses the main window's native caption buttons and DPI-aware TitleBar adapter.
sealed class SFTPTransferWindowChrome : IDisposable
{
    readonly Window window;
    readonly nint ownerHandle;
    readonly Grid surface;
    readonly TitleBar bar=new(){Title=L("文件传输","File transfers")};
    readonly TitleBarLayout layout;
    bool placed,adjusting;
    readonly double initialWidth,initialHeight,minWidth,minHeight;
    [DllImport("user32.dll")]static extern uint GetDpiForWindow(nint window);
    [StructLayout(LayoutKind.Sequential)]struct CursorPoint {public int X,Y;}
    [DllImport("user32.dll")][return:MarshalAs(UnmanagedType.Bool)]static extern bool GetCursorPos(out CursorPoint point);
    [DllImport("user32.dll")][return:MarshalAs(UnmanagedType.Bool)]static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll",ExactSpelling=true)]static extern nint SendMessageW(nint window,uint message,nuint wParam,nint lParam);
    internal int HoverResetCount {get;private set;}
    double Scale=>Math.Max(1,GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(window))/96d);
    internal SFTPTransferWindowChrome(Window window,Window owner,Grid surface,Grid content,string? title=null,double width=880,double height=620,double minimumWidth=640,double minimumHeight=420)
        : this(window, WinRT.Interop.WindowNative.GetWindowHandle(owner), surface, content, title, width, height, minimumWidth, minimumHeight)
    {
    }
    internal SFTPTransferWindowChrome(Window window,nint ownerHandle,Grid surface,Grid content,string? title=null,double width=880,double height=620,double minimumWidth=640,double minimumHeight=420)
    {
        initialWidth=width;initialHeight=height;minWidth=minimumWidth;minHeight=minimumHeight;if(title!=null)bar.Title=title;
        this.window=window;this.ownerHandle=ownerHandle;this.surface=surface;
        surface.RowDefinitions.Add(new(){Height=GridLength.Auto});surface.RowDefinitions.Add(new());
        surface.Children.Add(bar);Grid.SetRow(content,1);surface.Children.Add(content);window.Content=surface;
        window.ExtendsContentIntoTitleBar=true;window.AppWindow.TitleBar.PreferredHeightOption=TitleBarHeightOption.Tall;window.SetTitleBar(bar);
        layout=new(window,bar,(_,_)=>{});window.AppWindow.Changed+=Changed;
    }
    void Changed(AppWindow sender,AppWindowChangedEventArgs args){if(args.DidSizeChange&&!adjusting)Constrain(false);}
    internal void Place()
    {
        if(!placed)
        {
            nint anchorHandle = ownerHandle != 0 ? ownerHandle : WinRT.Interop.WindowNative.GetWindowHandle(window);
            var anchorId = Microsoft.UI.Win32Interop.GetWindowIdFromWindow(anchorHandle);
            var bounds = AppWindow.GetFromWindowId(anchorId) ?? window.AppWindow;
            var work = DisplayArea.GetFromWindowId(bounds.Id, DisplayAreaFallback.Primary).WorkArea;
            double scale = Math.Max(1, GetDpiForWindow(anchorHandle) / 96d);
            int width=Math.Min((int)Math.Round(initialWidth*scale),Math.Max(1,work.Width-48));int height=Math.Min((int)Math.Round(initialHeight*scale),Math.Max(1,work.Height-48));
            int x=Math.Clamp(bounds.Position.X+(bounds.Size.Width-width)/2,work.X,work.X+work.Width-width),y=Math.Clamp(bounds.Position.Y+(bounds.Size.Height-height)/2,work.Y,work.Y+work.Height-height);
            adjusting=true;try{window.AppWindow.MoveAndResize(new(x,y,width,height));placed=true;}finally{adjusting=false;}
        }
        Constrain(true);
    }
    internal void BeforeShow()
    {
        nint handle=WinRT.Interop.WindowNative.GetWindowHandle(window);
        if(IsWindowVisible(handle)||!GetCursorPos(out var cursor))return;
        // WinUI can retain HTCLOSE hover when Closing is cancelled and the window
        // is hidden. Clear only this hidden window's non-client state before it is
        // painted again; do not move the pointer or suppress real hover feedback.
        // https://github.com/microsoft/microsoft-ui-xaml/issues/12232
        nint position=unchecked((nint)((uint)(ushort)cursor.X|((uint)(ushort)cursor.Y<<16)));
        SendMessageW(handle,0x00A0 /* WM_NCMOUSEMOVE */,0 /* HTNOWHERE */,position);
        HoverResetCount++;
    }
    void Constrain(bool position)
    {
        if(adjusting||!placed||window.AppWindow.Presenter is not OverlappedPresenter {State:OverlappedPresenterState.Restored})return;
        var app=window.AppWindow;var work=DisplayArea.GetFromWindowId(app.Id,DisplayAreaFallback.Primary).WorkArea;
        int width=Math.Clamp(app.Size.Width,Math.Min((int)Math.Round(minWidth*Scale),work.Width),work.Width),height=Math.Clamp(app.Size.Height,Math.Min((int)Math.Round(minHeight*Scale),work.Height),work.Height);
        int x=position?Math.Clamp(app.Position.X,work.X,work.X+work.Width-width):app.Position.X,y=position?Math.Clamp(app.Position.Y,work.Y,work.Y+work.Height-height):app.Position.Y;
        if(width==app.Size.Width&&height==app.Size.Height&&x==app.Position.X&&y==app.Position.Y)return;
        adjusting=true;try{app.MoveAndResize(new RectInt32(x,y,width,height));}finally{adjusting=false;}
    }
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes)
    {
        surface.RequestedTheme=source.RequestedTheme;surface.Language=source.Language;
        foreach(var pair in brushes)surface.Resources[pair.Key]=pair.Value;
        if(!brushes.TryGetValue("ApplicationPageBackgroundThemeBrush",out var bg)||!brushes.TryGetValue("TextFillColorPrimaryBrush",out var fg))return;
        surface.Background=bar.Background=bg;bar.Foreground=fg;
        var title=window.AppWindow.TitleBar;title.BackgroundColor=title.ButtonBackgroundColor=title.InactiveBackgroundColor=title.ButtonInactiveBackgroundColor=bg.Color;
        title.ForegroundColor=title.ButtonForegroundColor=title.ButtonInactiveForegroundColor=fg.Color;
        title.ButtonHoverBackgroundColor=brushes["SubtleFillColorSecondaryBrush"].Color;title.ButtonPressedBackgroundColor=title.ButtonHoverBackgroundColor;
        title.ButtonHoverForegroundColor=title.ButtonPressedForegroundColor=fg.Color;
    }
    public void Dispose(){window.AppWindow.Changed-=Changed;layout.Dispose();}
}
