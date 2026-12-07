using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Markup;
using ShapePath=Microsoft.UI.Xaml.Shapes.Path;
namespace Ion.App;

// Fixed slots keep the type visible during activity and keep the title stationary.
sealed class SessionIdentityView : Grid
{
    readonly ShapePath icon=new(){Width=16,Height=16,StrokeThickness=1.2,VerticalAlignment=VerticalAlignment.Center};
    readonly TextBlock activity=new(){Width=14,FontSize=14,FontFamily=new("Segoe UI Symbol"),VerticalAlignment=VerticalAlignment.Center,TextAlignment=TextAlignment.Center};
    SessionKind? kind;
    internal SessionKind? Kind=>kind;
    internal string ActivityFrame=>activity.Text;
    internal bool Busy=>activity.Text.Length>0;
    internal double SlotWidth=>34;
    public SessionIdentityView()
    {
        Width=34;ColumnSpacing=4;IsHitTestVisible=false;
        ColumnDefinitions.Add(new(){Width=new GridLength(16)});ColumnDefinitions.Add(new(){Width=new GridLength(14)});
        Children.Add(icon);Grid.SetColumn(activity,1);Children.Add(activity);
        AutomationProperties.SetAccessibilityView(icon,AccessibilityView.Raw);AutomationProperties.SetAccessibilityView(activity,AccessibilityView.Raw);
    }
    internal void Foreground(Brush brush){icon.Stroke=brush;activity.Foreground=brush;}
    internal void Update(SessionKind value,string frame)
    {
        if(kind!=value)
        {
            kind=value;
            string data=value switch{
                SessionKind.PowerShell=>"M4,3 L15,3 L12,13 L1,13 Z M6,5 L9,7.5 L5,10 M8,11 L11,11",
                SessionKind.CommandPrompt=>"M1,2 L15,2 L15,14 L1,14 Z M1,5 L15,5 M4,7 L6,9 L4,11 M8,11 L11,11",
                SessionKind.SSH=>"M1,5 L13,5 M10,2 L13,5 L10,8 M15,11 L3,11 M6,8 L3,11 L6,14",
                _=>"M1,2 L15,2 L15,14 L1,14 Z M4,6 L7,8 L4,10 M9,11 L12,11"};
            icon.Data=(Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry),data);
        }
        if(activity.Text!=frame)activity.Text=frame;
    }
}
