using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Windowing;

namespace Ion.App;

// Scoped adapter for the pinned WinUI TitleBar template. AppWindow insets are physical
// pixels; XAML columns are DIPs. Keep the system caption buttons and native hit testing.
// Recheck the named padding columns when upgrading Microsoft.WindowsAppSDK.WinUI.
sealed class TitleBarLayout : IDisposable
{
    readonly Window window;
    readonly TitleBar bar;
    readonly Action<string,object> log;
    Grid? templateGrid;
    ColumnDefinition? left,right;
    bool warned,disposed;
    (double Scale,int Left,int Right)? lastLogged;
    internal TitleBarLayout(Window window,TitleBar bar,Action<string,object> log)
    {
        this.window=window;this.bar=bar;this.log=log;
        bar.LayoutUpdated+=Layout;window.AppWindow.Changed+=WindowChanged;
    }
    void Layout(object? sender,object args)=>Synchronize();
    void WindowChanged(AppWindow sender,AppWindowChangedEventArgs args)=>bar.DispatcherQueue.TryEnqueue(()=>Synchronize());
    internal bool Synchronize()
    {
        if(disposed || bar.XamlRoot==null)return false;
        if(templateGrid==null || VisualTreeHelper.GetParent(templateGrid)==null)
        {
            templateGrid=FindGrid(bar);left=templateGrid?.FindName("LeftPaddingColumn") as ColumnDefinition;right=templateGrid?.FindName("RightPaddingColumn") as ColumnDefinition;
        }
        if(left==null || right==null)
        {
            // Preserve the SDK layout if a future template no longer has these parts.
            if(bar.IsLoaded && !warned){warned=true;log("titlebar-template-unavailable",new{ });}return false;
        }
        double scale=bar.XamlRoot.RasterizationScale;if(!double.IsFinite(scale) || scale<=0)return false;
        var caption=window.AppWindow.TitleBar;bool rtl=bar.FlowDirection==FlowDirection.RightToLeft;
        double leftDip=(rtl?caption.RightInset:caption.LeftInset)/scale,rightDip=(rtl?caption.LeftInset:caption.RightInset)/scale;
        var metrics=(scale,caption.LeftInset,caption.RightInset);
        if(caption.RightInset+caption.LeftInset>0 && lastLogged!=metrics)
        {
            log("titlebar-insets",new{scale,leftPixels=caption.LeftInset,rightPixels=caption.RightInset,leftBefore=left.Width.Value,rightBefore=right.Width.Value,leftDip,rightDip});lastLogged=metrics;
        }
        bool changed=false;
        if(Math.Abs(left.Width.Value-leftDip)>.01){left.Width=new GridLength(leftDip);changed=true;}
        if(Math.Abs(right.Width.Value-rightDip)>.01){right.Width=new GridLength(rightDip);changed=true;}
        if(changed)bar.DispatcherQueue.TryEnqueue(()=>{if(!disposed)bar.RecomputeDragRegions();});
        return true;
    }
    static Grid? FindGrid(DependencyObject node)
    {
        if(node is Grid grid && grid.FindName("LeftPaddingColumn") is ColumnDefinition left && grid.ColumnDefinitions.Contains(left) && grid.FindName("RightPaddingColumn") is ColumnDefinition right && grid.ColumnDefinitions.Contains(right))return grid;
        for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++){var found=FindGrid(VisualTreeHelper.GetChild(node,i));if(found!=null)return found;}return null;
    }
    public void Dispose(){disposed=true;bar.LayoutUpdated-=Layout;window.AppWindow.Changed-=WindowChanged;}
}
