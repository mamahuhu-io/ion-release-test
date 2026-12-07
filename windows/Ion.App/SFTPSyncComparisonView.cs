using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Documents;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;

// One bounded viewport and virtualized rows: a large document must never become
// one oversized native text layout. Copy always uses the unmodified snapshot.
sealed class SFTPSyncComparisonView : Grid
{
    readonly ListView rows=new(){Name="ComparisonRows",SelectionMode=ListViewSelectionMode.None,IsItemClickEnabled=false,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly List<SFTPSyncDisplayLine> segments=[];
    readonly SFTPTextNavigation navigation=new();
    readonly TextBox query=new(){PlaceholderText=L("查找文本","Find text"),MinWidth=160,MaxWidth=360};
    readonly TextBlock differenceCount=new(){VerticalAlignment=VerticalAlignment.Center},searchCount=new(){VerticalAlignment=VerticalAlignment.Center},status=new(){FontSize=12,Opacity=.7,TextWrapping=TextWrapping.Wrap};
    readonly Button previous=new(){Content="↑"},next=new(){Content="↓"},previousMatch=new(){Content="↑"},nextMatch=new(){Content="↓"};
    readonly FlowPanel searchBar=new(){Spacing=8,Visibility=Visibility.Collapsed};
    readonly SFTPTextComparison model;
    readonly int[][] lineStarts;
    readonly SFTPSyntaxPreview? syntax;
    SFTPHighlightResult?[] colors = new SFTPHighlightResult?[2];
    SFTPTextSearch matches=new([],[]);
    string byteStatus="";
    string? lastQuery;
    int locateGeneration;
    bool unloaded;
    readonly List<FrameworkElement> information=[];
    internal SFTPSyncComparisonView(SFTPSyncTextPreview snapshot,string local,string remote,bool upload,SFTPHighlighter? highlighter=null)
    {
        model=new(snapshot.Local,snapshot.Remote);navigation.Reset(model.Differences.Count);
        lineStarts = [LineStarts(snapshot.Local), LineStarts(snapshot.Remote)];
        RowSpacing=8;Padding=new Thickness(12);
        RowDefinitions.Add(new(){Height=GridLength.Auto});RowDefinitions.Add(new(){Height=GridLength.Auto});RowDefinitions.Add(new(){Height=new GridLength(1,GridUnitType.Star)});RowDefinitions.Add(new(){Height=GridLength.Auto});
        var toolbar=new FlowPanel{Spacing=8};var details=new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton{Content=L("文件信息","File information")};
        ToolTipService.SetToolTip(previous,L("上一个差异","Previous difference"));ToolTipService.SetToolTip(next,L("下一个差异","Next difference"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(previous,L("上一个差异","Previous difference"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(next,L("下一个差异","Next difference"));
        previous.Click+=(_,_)=>MoveDifference(false);next.Click+=(_,_)=>MoveDifference(true);
        toolbar.Children.Add(previous);toolbar.Children.Add(differenceCount);toolbar.Children.Add(next);
        var find=new Button{Content=L("查找…","Find…")};find.Click+=(_,_)=>OpenSearch();ToolTipService.SetToolTip(find,"Ctrl+F");toolbar.Children.Add(find);toolbar.Children.Add(details);
        foreach(bool left in new[]{true,false}){var copy=new Button{Content=left?L("复制本地文本","Copy local text"):L("复制远端文本","Copy remote text"),IsEnabled=(left?snapshot.Local:snapshot.Remote)!=null};copy.Click+=(_,_)=>{var data=new DataPackage();data.SetText((left?snapshot.Local:snapshot.Remote)!);Clipboard.SetContent(data);};toolbar.Children.Add(copy);}var top=new StackPanel{Spacing=8};top.Children.Add(toolbar);
        searchBar.Children.Add(query);searchBar.Children.Add(searchCount);searchBar.Children.Add(previousMatch);searchBar.Children.Add(nextMatch);var closeSearch=new Button{Content="×"};searchBar.Children.Add(closeSearch);top.Children.Add(searchBar);Children.Add(top);
        if (highlighter != null)
        {
            syntax = new(highlighter, 2, result =>
            {
                colors = result;
                RecolorVisibleRows();
            });
            syntax.SetDocument(0, local, snapshot.Local);
            syntax.SetDocument(1, remote, snapshot.Remote);
            var menu = new MenuFlyout();
            menu.Items.Add(syntax.LanguageMenu);
            var more = new DropDownButton { Content = L("更多", "More"), Flyout = menu };
            toolbar.Children.Add(more);
            void UpdateMenu() => more.Visibility = syntax.LanguageMenu.Visibility;
            syntax.LanguageMenu.RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => UpdateMenu());
            UpdateMenu();
            Loaded += (_, _) => syntax.Attach();
            Unloaded += (_, _) => syntax.Dispose();
            ActualThemeChanged += (_, _) => RecolorVisibleRows();
        }
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(query,L("查找文本","Find text"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(previousMatch,L("上一个匹配行","Previous matching line"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(nextMatch,L("下一个匹配行","Next matching line"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(closeSearch,L("关闭搜索","Close search"));
        query.TextChanged+=(_,_)=>Search(query.Text);previousMatch.Click+=(_,_)=>MoveSearch(false);nextMatch.Click+=(_,_)=>MoveSearch(true);closeSearch.Click+=(_,_)=>CloseSearch();
        KeyDown+=(_,e)=>{bool shift=(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift)&Windows.UI.Core.CoreVirtualKeyStates.Down)!=0;bool ctrl=(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)&Windows.UI.Core.CoreVirtualKeyStates.Down)!=0;
            if(ctrl&&e.Key==Windows.System.VirtualKey.F){OpenSearch();e.Handled=true;}else if(e.Key==Windows.System.VirtualKey.F3){OpenSearch(false);MoveSearch(!shift);e.Handled=true;}else if(e.Key==Windows.System.VirtualKey.Escape&&searchBar.Visibility==Visibility.Visible){CloseSearch();e.Handled=true;}else if(query.FocusState!=FocusState.Unfocused&&e.Key==Windows.System.VirtualKey.Enter){MoveSearch(!shift);e.Handled=true;}};
        Loaded+=(_,_)=>{unloaded=false;if(navigation.DifferenceIndex>=0)Locate(model.Differences[navigation.DifferenceIndex].FirstRow);};Unloaded+=(_,_)=>{unloaded=true;locateGeneration++;};
        var headers=new Grid{ColumnSpacing=12};headers.ColumnDefinitions.Add(new());headers.ColumnDefinitions.Add(new());
        foreach(bool left in new[]{true,false}){
            var stack=new StackPanel{Spacing=4};stack.Children.Add(new TextBlock{Text=(left?L("本地","Local"):L("远端","Remote"))+(left==upload?L(" · 来源"," · Source"):L(" · 目标"," · Target")),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});
            var value=left?snapshot.Local:snapshot.Remote;if(value==null||value.Length==0)stack.Children.Add(new TextBlock{Text=value==null?L("此侧不存在文件","File does not exist on this side"):L("空文件 · 0 B","Empty file · 0 B"),Opacity=.7,FontSize=12});
            var path=new TextBlock{Text=left?local:remote,TextTrimming=TextTrimming.CharacterEllipsis,IsTextSelectionEnabled=true};ToolTipService.SetToolTip(path,path.Text);stack.Children.Add(path);
            var info=new TextBlock{Text=$"{(left?snapshot.LocalBytes:snapshot.RemoteBytes)?.ToString("N0")??"—"} B · SHA-256\n"+((left?snapshot.LocalSHA256:snapshot.RemoteSHA256)??"—"),TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,FontSize=12,Opacity=.7,Visibility=Visibility.Collapsed};information.Add(info);stack.Children.Add(info);Grid.SetColumn(stack,left?0:1);headers.Children.Add(stack);
        }
        details.Checked+=(_,_)=>information.ForEach(x=>x.Visibility=Visibility.Visible);details.Unchecked+=(_,_)=>information.ForEach(x=>x.Visibility=Visibility.Collapsed);Grid.SetRow(headers,1);Children.Add(headers);
        foreach(var line in model.Rows)segments.Add(new(line));
        if(segments.Count==0)segments.Add(new(new(snapshot.Local==null?L("此侧不存在文件","File does not exist on this side"):L("空文件 · 0 B","Empty file · 0 B"),snapshot.Remote==null?L("此侧不存在文件","File does not exist on this side"):L("空文件 · 0 B","Empty file · 0 B"),"","",0,0,0,"equal")));
        rows.ItemTemplate=(DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("""
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"><Grid ColumnSpacing="12" HorizontalAlignment="Stretch" Background="{Binding Background}"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            <Grid Padding="2" ColumnSpacing="8"><Grid.ColumnDefinitions><ColumnDefinition Width="46"/><ColumnDefinition/></Grid.ColumnDefinitions><TextBlock Text="{Binding LocalNumber}" Opacity="0.45" FontFamily="Cascadia Mono" FontSize="12"/><Grid Grid.Column="1"><TextBlock x:Name="LocalPlain" Text="{Binding Left}" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono" FontSize="13"/><TextBlock x:Name="LocalText" Visibility="Collapsed" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono" FontSize="13"/></Grid></Grid>
            <Grid Grid.Column="1" Padding="2" ColumnSpacing="8"><Grid.ColumnDefinitions><ColumnDefinition Width="46"/><ColumnDefinition/></Grid.ColumnDefinitions><TextBlock Text="{Binding RemoteNumber}" Opacity="0.45" FontFamily="Cascadia Mono" FontSize="12"/><Grid Grid.Column="1"><TextBlock x:Name="RemotePlain" Text="{Binding Right}" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono" FontSize="13"/><TextBlock x:Name="RemoteText" Visibility="Collapsed" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono" FontSize="13"/></Grid></Grid>
            </Grid></DataTemplate>
            """);
        var style=new Style(typeof(ListViewItem));style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty,HorizontalAlignment.Stretch));style.Setters.Add(new Setter(Control.PaddingProperty,new Thickness(0)));rows.ItemContainerStyle=style;
        rows.ContainerContentChanging += (_, args) =>
        {
            if (syntax == null || args.InRecycleQueue) return;
            if (!DrawRow(args.ItemContainer, args.ItemIndex))
                args.RegisterUpdateCallback((_, later) => DrawRow(later.ItemContainer, later.ItemIndex));
        };
        rows.ItemsSource=segments;
        ScrollViewer.SetHorizontalScrollBarVisibility(rows,ScrollBarVisibility.Disabled);ScrollViewer.SetVerticalScrollBarVisibility(rows,ScrollBarVisibility.Auto);Grid.SetRow(rows,2);Children.Add(rows);
        byteStatus=(snapshot.LocalSHA256!=null&&snapshot.LocalSHA256==snapshot.RemoteSHA256?L("字节相同","Bytes match"):L("字节不同","Bytes differ"))+" · "+L("快照 · 只读","Snapshot · Read only");var footer = new StackPanel { Spacing = 2 };
        footer.Children.Add(status);
        if (syntax != null) footer.Children.Add(syntax.Status);
        Grid.SetRow(footer, 3);
        Children.Add(footer);
        UpdateNavigation();
    }
    static int[] LineStarts(string? text)
    {
        var normalized = SFTPHighlighterProtocol.Normalize(text ?? "");
        var starts = new List<int> { 0 };
        for (int i = 0; i < normalized.Length; i++)
            if (normalized[i] == '\n') starts.Add(i + 1);
        return starts.ToArray();
    }

    void RecolorVisibleRows()
    {
        if (rows.ItemsPanelRoot is not {} panel) return;
        foreach (var child in panel.Children)
            if (child is ListViewItem item) DrawRow(item, rows.IndexFromContainer(item));
    }

    bool DrawRow(SelectorItem item, int index)
    {
        if (item.ContentTemplateRoot is not FrameworkElement content ||
            content.FindName("LocalText") is not TextBlock left ||
            content.FindName("RemoteText") is not TextBlock right ||
            content.FindName("LocalPlain") is not TextBlock leftPlain ||
            content.FindName("RemotePlain") is not TextBlock rightPlain)
            return false;
        if (index < 0 || index >= segments.Count) return true;
        var segment = segments[index];
        var row = index < model.Rows.Count ? model.Rows[index] : null;
        var pair = row == null ? null : model.Pairs[row.Pair];
        DrawText(left, leftPlain, segment.Left, 0, pair?.LocalLine, row?.LocalOffset ?? -1);
        DrawText(right, rightPlain, segment.Right, 1, pair?.RemoteLine, row?.RemoteOffset ?? -1);
        return true;
    }

    void DrawText(TextBlock block, TextBlock plain, string text, int side, int? line, int column)
    {
        var spans = colors[side]?.Spans;
        block.Inlines.Clear();
        block.Visibility = Visibility.Collapsed;
        plain.Visibility = Visibility.Visible;
        if (spans == null || spans.Count == 0 || line == null || column < 0 || text.Length == 0) return;

        int start = lineStarts[side][line.Value - 1] + column;
        int end = start + text.Length;
        int low = 0, high = spans.Count;
        while (low < high)
        {
            int middle = (low + high) / 2;
            if (spans[middle].End <= start) low = middle + 1;
            else high = middle;
        }

        int position = start;
        for (int i = low; i < spans.Count && spans[i].Start < end; i++)
        {
            var span = spans[i];
            if (SFTPSyntaxPreview.ColorFor(span.Role, ActualTheme) is not {} color) continue;
            int from = Math.Max(start, span.Start), to = Math.Min(end, span.End);
            if (position < from) block.Inlines.Add(new Run { Text = text[(position - start)..(from - start)] });
            block.Inlines.Add(new Run { Text = text[(from - start)..(to - start)], Foreground = new SolidColorBrush(color) });
            position = to;
        }
        if (position == start) return;
        if (position < end) block.Inlines.Add(new Run { Text = text[(position - start)..] });
        block.Visibility = Visibility.Visible;
        plain.Visibility = Visibility.Collapsed;
    }

    void OpenSearch(bool focus=true){searchBar.Visibility=Visibility.Visible;UpdateNavigation();if(focus)query.Focus(FocusState.Programmatic);}
    void CloseSearch(){searchBar.Visibility=Visibility.Collapsed;UpdateNavigation();rows.Focus(FocusState.Programmatic);}
    internal void Search(string text){if(query.Text!=text)query.Text=text;if(lastQuery==text)return;lastQuery=text;matches=model.Search(text);navigation.ResetSearch(matches.Targets.Length);UpdateNavigation();if(matches.Targets.Length>0)Locate(matches.Targets[0]);}
    internal void MoveSearch(bool forward){navigation.MoveSearch(matches.Targets.Length,forward);UpdateNavigation();if(navigation.SearchIndex>=0)Locate(matches.Targets[navigation.SearchIndex]);}
    internal void MoveDifference(bool forward){bool wrapped=navigation.MoveDifference(model.Differences.Count,forward);UpdateNavigation();if(wrapped)status.Text+=" · "+L("已循环到另一端","Wrapped to the other end");if(navigation.DifferenceIndex>=0)Locate(model.Differences[navigation.DifferenceIndex].FirstRow);}
    void UpdateNavigation(){previous.IsEnabled=next.IsEnabled=model.Differences.Count>0;previousMatch.IsEnabled=nextMatch.IsEnabled=matches.Targets.Length>0;
        differenceCount.Text=$"{navigation.DifferenceIndex+1}/{model.Differences.Count}";searchCount.Text=query.Text.Length==0?"":$"{navigation.SearchIndex+1}/{matches.Targets.Length} "+L("行","lines");
        status.Text=(!model.ComparisonAvailable?L("差异过于复杂，当前按行查看；差异跳转不可用","Comparison too complex; showing original lines; difference navigation unavailable"):model.Differences.Count==0?L("没有文本差异","No text differences"):Location())+" · "+byteStatus;
        int first=-1,last=-1;if(navigation.DifferenceIndex>=0){var group=model.Differences[navigation.DifferenceIndex];first=group.FirstRow;last=group.LastRow;}
        for(int i=0;i<segments.Count;i++)segments[i].Highlight(searchBar.Visibility==Visibility.Visible&&matches.Highlighted.Contains(i),i>=first&&i<=last);
    }
    string Location(){var d=model.Differences[navigation.DifferenceIndex];static string Range(int? a,int? b)=>a==null?"—":a==b?$"L{a}":$"L{a}–{b}";return L("差异","Difference")+$" {navigation.DifferenceIndex+1}/{model.Differences.Count} · "+L("本地","Local")+" "+Range(d.LocalStart,d.LocalEnd)+" · "+L("远端","Remote")+" "+Range(d.RemoteStart,d.RemoteEnd);}
    async void Locate(int index){int stamp=++locateGeneration;try{for(int i=0;i<8;i++){if(unloaded||stamp!=locateGeneration)return;rows.ScrollIntoView(segments[index]);await Task.Delay(60);if(unloaded||stamp!=locateGeneration)return;rows.UpdateLayout();if(rows.ContainerFromIndex(index) is ListViewItem item&&item.ActualHeight>0){var point=item.TransformToVisual(rows).TransformPoint(new(0,0));if(point.Y>=-1&&point.Y<rows.ActualHeight-1)return;}}if(stamp==locateGeneration)status.Text+=" · "+L("目标未显示，请再次跳转","Target not visible; navigate again");}catch(Exception ex){if(!unloaded&&stamp==locateGeneration)status.Text+=" · "+L("无法定位：","Cannot locate: ")+ex.Message;}}
    internal int DifferenceIndex=>navigation.DifferenceIndex;
    internal int SearchIndex=>navigation.SearchIndex;
    internal int MatchCount=>matches.Targets.Length;
    internal int DifferenceGroups=>model.Differences.Count;
    internal ListView Rows=>rows;
}

public sealed class SFTPSyncDisplayLine : System.ComponentModel.INotifyPropertyChanged
{
    readonly SFTPTextSegment source;
    public string Left=>source.Left;
    public string Right=>source.Right;
    public string LocalNumber=>(source.Kind=="removed"?"− ":source.Kind=="changed"?"≠ ":"")+source.LocalNumber;
    public string RemoteNumber=>(source.Kind=="added"?"+ ":source.Kind=="changed"?"≠ ":"")+source.RemoteNumber;
    public SolidColorBrush Background {get;private set;}=new(Microsoft.UI.Colors.Transparent);
    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;
    public SFTPSyncDisplayLine(SFTPTextSegment source)=>this.source=source;
    public void Highlight(bool search,bool current){var color=search?Windows.UI.Color.FromArgb(65,220,160,0):current?Windows.UI.Color.FromArgb(45,80,150,240):source.Kind!="equal"?Windows.UI.Color.FromArgb(24,140,140,140):Microsoft.UI.Colors.Transparent;if(Background.Color==color)return;Background=new(color);PropertyChanged?.Invoke(this,new(nameof(Background)));}
}
