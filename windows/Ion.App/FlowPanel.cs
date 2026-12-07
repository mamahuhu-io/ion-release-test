using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace Ion.App;

// Wrap command rows to keep every action reachable at high DPI/narrow widths.
sealed class FlowPanel : Panel
{
    public double Spacing { get; set; } = 6;
    protected override Size MeasureOverride(Size available)
    {
        double limit=double.IsFinite(available.Width)?Math.Max(1,available.Width):double.MaxValue;
        double x=0,y=0,rowHeight=0,width=0;
        foreach(var child in Children)
        {
            child.Measure(new Size(limit,double.PositiveInfinity));var size=child.DesiredSize;
            if(x>0 && x+size.Width>limit){y+=rowHeight+Spacing;x=0;rowHeight=0;}
            width=Math.Max(width,x+size.Width);x+=size.Width+Spacing;rowHeight=Math.Max(rowHeight,size.Height);
        }
        return new Size(Math.Min(limit,width),y+rowHeight);
    }
    protected override Size ArrangeOverride(Size final)
    {
        double x=0,y=0,rowHeight=0;
        foreach(var child in Children)
        {
            var size=child.DesiredSize;
            if(x>0 && x+size.Width>final.Width){y+=rowHeight+Spacing;x=0;rowHeight=0;}
            child.Arrange(new Rect(x,y,Math.Min(size.Width,final.Width),size.Height));x+=size.Width+Spacing;rowHeight=Math.Max(rowHeight,size.Height);
        }
        return final;
    }
}
