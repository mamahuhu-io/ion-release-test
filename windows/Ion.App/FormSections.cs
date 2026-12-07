using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Media;
using static Ion.Platform.UILanguage;
namespace Ion.App;

// Fields are reparented once, never copied: navigation preserves edits and secrets.
static class FormSections
{
    static readonly System.Runtime.CompilerServices.ConditionalWeakTable<TextBlock,ProgressRing> indicators=new();
    internal static void Busy(TextBlock status,bool busy)
    {if(indicators.TryGetValue(status,out var ring)){ring.IsActive=busy;ring.Visibility=busy?Visibility.Visible:Visibility.Collapsed;}}
    internal static Grid WithStatus(UIElement content,TextBlock status)
    {
        var grid=new Grid {RowSpacing=12};grid.RowDefinitions.Add(new());grid.RowDefinitions.Add(new(){Height=GridLength.Auto});grid.Children.Add(content);
        var result=new Grid{ColumnSpacing=12};result.ColumnDefinitions.Add(new(){Width=GridLength.Auto});result.ColumnDefinitions.Add(new());
        var ring=new ProgressRing{Width=20,Height=20,IsActive=false,Visibility=Visibility.Collapsed,VerticalAlignment=VerticalAlignment.Top};AutomationProperties.SetName(ring,L("正在处理","Working"));indicators.Add(status,ring);result.Children.Add(ring);
        var scroll=new ScrollViewer {Content=status,MaxHeight=120,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};Grid.SetColumn(scroll,1);result.Children.Add(scroll);
        var border=Card(result);border.Padding=new Thickness(12);
        Grid.SetRow(border,1);grid.Children.Add(border);status.IsTextSelectionEnabled=true;status.TextWrapping=TextWrapping.Wrap;
        void Update()=>border.Visibility=string.IsNullOrWhiteSpace(status.Text)?Visibility.Collapsed:Visibility.Visible;
        status.RegisterPropertyChangedCallback(TextBlock.TextProperty,(_,_)=>Update());Update();
        AccessibleUI.Status(status,L("操作结果","Operation result"));return grid;
    }
    internal static Border Card(UIElement content)
    {
        var border=(Border)Microsoft.UI.Xaml.Markup.XamlReader.Load("<Border xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" CornerRadius=\"8\" BorderThickness=\"1\" Background=\"{ThemeResource LayerFillColorDefaultBrush}\" BorderBrush=\"{ThemeResource CardStrokeColorDefaultBrush}\"/>");border.Child=content;return border;
    }
    internal static FormSectionView Create(StackPanel source,params (string Title,UIElement Start)[] sections)
    {
        var children=source.Children.ToArray();source.Children.Clear();var pages=new List<(string,UIElement)>();
        for(int i=0;i<sections.Length;i++)
        {
            int begin=Array.IndexOf(children,sections[i].Start),end=i+1<sections.Length?Array.IndexOf(children,sections[i+1].Start):children.Length;
            if(begin<0 || end<begin)throw new InvalidOperationException("Invalid form section");
            var panel=new StackPanel{Spacing=16,Padding=new Thickness(20),HorizontalAlignment=HorizontalAlignment.Stretch};
            for(int j=begin;j<end;j++)
            {
                if(children[j] is Control field && field is not Button && field is not CheckBox){field.MaxWidth=560;field.HorizontalAlignment=HorizontalAlignment.Stretch;}
                panel.Children.Add(children[j]);
            }
            AccessibleUI.Prepare(panel);
            var card=Card(panel);
            pages.Add((sections[i].Title,new ScrollViewer {Content=card,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(0,0,8,8)}));
        }
        return new(pages);
    }
}

// Side navigation on wide pages; a labelled selector keeps every section reachable on narrow pages.
sealed class FormSectionView : Grid
{
    readonly ListView navigation=new(){SelectionMode=ListViewSelectionMode.Single,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly ComboBox compact=new(){HorizontalAlignment=HorizontalAlignment.Stretch};
    readonly ContentControl host=new(){HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch};
    readonly IReadOnlyList<(string Title,UIElement Body)> pages;
    int selected=-1;
    internal int SelectedIndex
    {
        get=>selected;
        set{if(value<0 || value>=pages.Count || selected==value)return;selected=value;navigation.SelectedIndex=value;compact.SelectedIndex=value;host.Content=pages[value].Body;}
    }
    internal bool Compact=>compact.Visibility==Visibility.Visible;
    internal UIElement SelectedContent=>pages[selected].Body;
    internal Control Selector=>Compact?compact:navigation;
    internal FormSectionView(IReadOnlyList<(string Title,UIElement Body)> pages)
    {
        this.pages=pages;ColumnSpacing=24;RowSpacing=12;MaxWidth=1120;HorizontalAlignment=HorizontalAlignment.Stretch;
        ColumnDefinitions.Add(new(){Width=new GridLength(192)});ColumnDefinitions.Add(new());RowDefinitions.Add(new(){Height=GridLength.Auto});RowDefinitions.Add(new());
        var names=pages.Select(p=>p.Title).ToArray();navigation.ItemsSource=names;compact.ItemsSource=names;
        string name=L("页面分区","Page sections");AutomationProperties.SetName(navigation,name);AutomationProperties.SetName(compact,name);
        compact.PlaceholderText=name;Grid.SetColumnSpan(compact,2);Children.Add(compact);Grid.SetRow(navigation,1);Children.Add(navigation);Grid.SetRow(host,1);Grid.SetColumn(host,1);Children.Add(host);
        navigation.SelectionChanged+=(_,_)=>SelectedIndex=navigation.SelectedIndex;compact.SelectionChanged+=(_,_)=>SelectedIndex=compact.SelectedIndex;
        SizeChanged+=(_,_)=>Resize();Loaded+=(_,_)=>Resize();SelectedIndex=0;
    }
    void Resize()
    {
        bool narrow=ActualWidth<760;compact.Visibility=narrow?Visibility.Visible:Visibility.Collapsed;navigation.Visibility=narrow?Visibility.Collapsed:Visibility.Visible;
        ColumnDefinitions[0].Width=new GridLength(narrow?0:192);ColumnSpacing=narrow?0:24;
        Grid.SetColumn(host,narrow?0:1);Grid.SetColumnSpan(host,narrow?2:1);
    }
}
