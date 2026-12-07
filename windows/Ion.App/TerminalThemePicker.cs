using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Automation;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed class TerminalThemePicker : StackPanel
{
    readonly TextBox search=new(){Header=L("搜索终端配色","Search terminal themes"),PlaceholderText=L("输入主题名称…","Theme name…")};
    readonly ComboBox choices=new(){Header=L("终端配色主题","Terminal color theme"),HorizontalAlignment=HorizontalAlignment.Stretch,MaxDropDownHeight=280};
    readonly TextBlock current=new(){TextWrapping=TextWrapping.Wrap,FontSize=12,Opacity=.75},hint=new(){TextWrapping=TextWrapping.Wrap,FontSize=12,Opacity=.75};
    readonly StackPanel sample=new(){Spacing=8,Padding=new Thickness(12)};
    readonly Border preview;
    bool legacyLight;
    bool filtering;
    string previewFont="Consolas",previewCursor="block";double previewSize=16;
    internal void ConfigureCursor(string value){previewCursor=value;Draw();}
    internal event Action? Changed;
    internal void ConfigurePreview(string font,double size){if(!double.IsFinite(size)||size is <10 or >32)return;previewFont=font;previewSize=size;Draw();}
    internal string SelectedId {get;private set;}
    internal TerminalThemePicker(Appearance appearance)
    {
        Spacing=12;previewCursor=appearance.CursorStyle;SelectedId=appearance.TerminalThemeId;legacyLight=appearance.LegacyTerminalLight??appearance.Theme=="light";preview=new(){Child=sample,CornerRadius=new CornerRadius(8)};
        var filters=new Grid{ColumnSpacing=12,RowSpacing=8};filters.ColumnDefinitions.Add(new());filters.ColumnDefinitions.Add(new());filters.RowDefinitions.Add(new(){Height=GridLength.Auto});filters.RowDefinitions.Add(new(){Height=GridLength.Auto});filters.Children.Add(search);Grid.SetColumn(choices,1);filters.Children.Add(choices);
        filters.SizeChanged+=(_,_)=>{bool narrow=filters.ActualWidth<540;Grid.SetColumn(choices,narrow?0:1);Grid.SetRow(choices,narrow?1:0);Grid.SetColumnSpan(search,narrow?2:1);Grid.SetColumnSpan(choices,narrow?2:1);};
        foreach(var child in new UIElement[]{filters,current,preview,hint})Children.Add(child);
        search.TextChanged+=(_,_)=>Filter();choices.SelectionChanged+=(_,_)=>{if(!filtering && choices.SelectedItem is TerminalTheme selected){SelectedId=selected.Id;Draw();Changed?.Invoke();}};
        search.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Enter && choices.Items.Count==1){choices.SelectedIndex=0;choices.Focus(FocusState.Keyboard);e.Handled=true;}};
        AutomationProperties.SetName(preview,L("终端配色预览","Terminal color preview"));AccessibleUI.Prepare(this);AccessibleUI.Status(hint,L("主题筛选结果","Theme search results"));Filter();Draw();
    }
    internal void ApplyDraft(Appearance value){previewCursor=value.CursorStyle;legacyLight=value.LegacyTerminalLight??value.Theme=="light";SelectedId=value.TerminalThemeId;ConfigurePreview(value.FontFamily,value.FontSize);Filter();Draw();Changed?.Invoke();}
    internal void Select(string id){SelectedId=id;Filter();Draw();Changed?.Invoke();}
    internal void Search(string query)=>search.Text=query;
    internal int MatchCount=>choices.Items.Count;
    void Filter()
    {
        filtering=true;var rows=TerminalThemes.Search(search.Text).ToList();
        if(search.Text.Length==0)rows.Insert(0,TerminalThemes.Legacy(legacyLight) with{Name=L("兼容配色（保留现有默认）","Legacy colors (existing defaults)")});
        choices.ItemsSource=rows;choices.SelectedItem=rows.FirstOrDefault(t=>t.Id==SelectedId);filtering=false;
        hint.Text=rows.Count==0?L("没有匹配的主题；当前选择保留。","No matching theme; current choice is retained."):global::Ion.Platform.UILanguage.F($"{rows.Count} 个选项。预览不影响现有会话，保存后应用。",$"{rows.Count} choices. Preview keeps sessions unchanged; save to apply.");
    }
    void Draw()
    {
        var t=TerminalThemes.Resolve(SelectedId,legacyLight);sample.Children.Clear();preview.Background=TerminalView.Brush(t.Background);
        current.Text=L("当前配色：","Current theme: ")+t.Name;
        if(TerminalThemes.Missing(SelectedId) || TerminalThemes.Warning!=null)current.Text+=L("（主题不可用，暂用兼容配色；原选择保留）"," (unavailable; using legacy colors, original choice retained)");
        var text=new TextBlock{FontFamily=new Microsoft.UI.Xaml.Media.FontFamily(previewFont),FontSize=previewSize,Foreground=TerminalView.Brush(t.Foreground),TextWrapping=TextWrapping.Wrap};
        text.Inlines.Add(new Run{Text="PS C:\\Workspace> ",Foreground=TerminalView.Brush(t.Palette[2])});text.Inlines.Add(new Run{Text="git status\n"});text.Inlines.Add(new Run{Text="main · 中文 / emoji 😀",Foreground=TerminalView.Brush(t.Palette[4])});sample.Children.Add(text);
        var palette=new FlowPanel{Spacing=3};foreach(uint color in t.Palette)palette.Children.Add(new Border{Width=22,Height=16,Background=TerminalView.Brush(color)});sample.Children.Add(palette);
        var states=new FlowPanel{Spacing=12};
        states.Children.Add(new Border{Background=TerminalView.Brush(t.SelectionBackground),Padding=new Thickness(4),Child=new TextBlock{Text=L("选中文本 selected text","selected text 中文"),FontFamily=new Microsoft.UI.Xaml.Media.FontFamily(previewFont),FontSize=previewSize,Foreground=TerminalView.Brush(t.SelectionForeground)}});
        double cursorWidth=Math.Max(10,previewSize*.625),cursorHeight=Math.Ceiling(previewSize*1.375);
        var cursor=new Grid{Width=cursorWidth,Height=cursorHeight};
        cursor.Children.Add(new Border{Background=previewCursor=="block"?TerminalView.Brush(t.CursorBackground):null,Child=new TextBlock{Text="A",FontFamily=new Microsoft.UI.Xaml.Media.FontFamily(previewFont),FontSize=previewSize,Foreground=TerminalView.Brush(previewCursor=="block"?t.CursorForeground:t.Foreground)}});
        if(previewCursor!="block")cursor.Children.Add(new Border{Width=previewCursor=="bar"?2:cursorWidth,Height=previewCursor=="underline"?2:cursorHeight,HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Bottom,Background=TerminalView.Brush(t.CursorBackground)});
        states.Children.Add(cursor);sample.Children.Add(states);
    }
}
