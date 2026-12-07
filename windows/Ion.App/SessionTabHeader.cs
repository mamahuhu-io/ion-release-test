using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Text;
using Windows.UI;
using ShapePath=Microsoft.UI.Xaml.Shapes.Path;
namespace Ion.App;

// Keep the stock TabViewItem layout and interaction. Only the selected painting fades
// into the terminal; inactive fills, hover colors, and border allocation stay unchanged.
sealed class SessionTabHeader : Grid
{
    readonly TabViewItem owner;
    internal SessionIdentityView Identity {get;} = new();
    readonly TextBlock label=new(){VerticalAlignment=VerticalAlignment.Center,TextTrimming=TextTrimming.CharacterEllipsis};
    readonly LinearGradientBrush fill=Gradient(),hover=Gradient(),pressed=Gradient(),outline=Gradient(),curve=Gradient();
    readonly SolidColorBrush text=new(),seam=new();
    internal bool Selected {get;private set;}
    internal Brush FillBrush=>fill;
    internal Brush OutlineBrush=>outline;
    internal Color Fill=>fill.GradientStops[0].Color;
    internal Color Outline=>outline.GradientStops[0].Color;
    internal Color EndColor=>fill.GradientStops[^1].Color;
    internal bool CurvesPainted {get;private set;}
    internal SessionTabHeader(TabViewItem tab)
    {
        owner=tab;Height=28;ColumnSpacing=4;ColumnDefinitions.Add(new(){Width=GridLength.Auto});ColumnDefinitions.Add(new());Children.Add(Identity);Grid.SetColumn(label,1);Children.Add(label);IsHitTestVisible=false;
        tab.Resources["TabViewItemHeaderBackground"]=fill;
        tab.Resources["TabViewItemHeaderBackgroundSelected"]=fill;
        tab.Resources["TabViewItemHeaderBackgroundPointerOver"]=hover;
        tab.Resources["TabViewItemHeaderBackgroundPressed"]=pressed;
        tab.Resources["TabViewItemBorderBrush"]=outline;
        tab.Resources["TabViewSelectedItemBorderBrush"]=outline;
        tab.Resources["TabViewItemBorderThickness"]=new Thickness(1);
        tab.Resources["TabViewSelectedItemBorderThickness"]=new Thickness(1);
        // Preserve the 40-DIP strip and its default inset; remove only the selected 1-DIP bottom gap.
        tab.Resources["TabViewSelectedItemHeaderMargin"]=new Thickness(-1,0,-1,0);
        foreach(string key in new[]{"TabViewItemHeaderCloseButtonForeground","TabViewItemHeaderPointerOverCloseButtonForeground","TabViewItemHeaderPressedCloseButtonForeground","TabViewItemHeaderSelectedCloseButtonForeground"})tab.Resources[key]=text;
        tab.Foreground=text;label.Foreground=text;Identity.Foreground(text);
        tab.Background=fill;tab.BorderBrush=outline;tab.BorderThickness=new Thickness(1);
        tab.Loaded+=(_,_)=>tab.DispatcherQueue.TryEnqueue(PaintCurves);
    }
    static LinearGradientBrush Gradient()
    {
        var brush=new LinearGradientBrush{StartPoint=new(.5,0),EndPoint=new(.5,1)};
        foreach(double offset in new[]{0d,.4,.86,1d})brush.GradientStops.Add(new(){Offset=offset});return brush;
    }
    static double Luminance(Color color)
    {
        double Linear(byte c){double v=c/255d;return v<=.04045?v/12.92:Math.Pow((v+.055)/1.055,2.4);}
        return .2126*Linear(color.R)+.7152*Linear(color.G)+.0722*Linear(color.B);
    }
    internal void Update(string title,bool selected,bool light,uint background)
    {
        Selected=selected;label.Text=title;label.FontWeight=selected?FontWeights.SemiBold:FontWeights.Normal;
        Color Blend(double amount)
        {
            uint target=light?0u:255u;byte C(int shift)=>(byte)Math.Round(((background>>shift)&255)*(1-amount)+target*amount);
            return Color.FromArgb(255,C(16),C(8),C(0));
        }
        seam.Color=Blend(0);
        // The gradient crosses every tint between its top and the original background.
        double foreground=Luminance(seam.Color)>.179?0:1;
        text.Color=foreground==0?Color.FromArgb(255,0,0,0):Color.FromArgb(255,255,255,255);
        double SafeTint(double amount)
        {
            while(amount>0)
            {
                double back=Luminance(Blend(amount));
                if((Math.Max(foreground,back)+.05)/(Math.Min(foreground,back)+.05)>=4.5)break;
                amount=Math.Max(0,amount-.01);
            }
            return amount;
        }
        void Paint(LinearGradientBrush brush,double tint)
        {
            double safe=selected?SafeTint(tint):tint;
            for(int i=0;i<4;i++)brush.GradientStops[i].Color=Blend(!selected?safe:i==0?safe:i==1?safe*.75:0);
        }
        Paint(fill,selected ? .16 : 0);Paint(hover,selected ? .18 : .075);Paint(pressed,selected ? .20 : .10);
        var edge=Blend(.32);
        for(int i=0;i<4;i++)outline.GradientStops[i].Color=Color.FromArgb((byte)(!selected?0:i==0?255:i==1?190:i==2?64:0),edge.R,edge.G,edge.B);
        for(int i=0;i<4;i++)curve.GradientStops[i].Color=Color.FromArgb((byte)(i==0?64:i==1?40:0),edge.R,edge.G,edge.B);
        owner.DispatcherQueue.TryEnqueue(PaintCurves);
    }
    void PaintCurves()
    {
        if(!Selected || !owner.IsSelected || owner.XamlRoot==null)return;
        int count=0;
        void Walk(DependencyObject node)
        {
            if(node is ShapePath path && path.Name is "LeftRadiusRenderArc" or "RightRadiusRenderArc"){path.Fill=curve;count++;}
            for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)Walk(VisualTreeHelper.GetChild(node,i));
        }
        Walk(owner);CurvesPainted=count==2;
    }
    public override string ToString()=>label.Text;
}
