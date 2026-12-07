using Ion.Platform;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI.Core;
using static Ion.Platform.UILanguage;

namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    // This browser belongs to one SSH session. POSIX paths are case-sensitive.
    readonly Dictionary<string, PreviewWindow> previewWindows = new(StringComparer.Ordinal);
    Grid? previewThemeSource;
    IReadOnlyDictionary<string, SolidColorBrush>? previewThemeBrushes;
    internal Action<Window>? PreviewObserver;

    sealed record PreviewWindow(Window Window, SFTPTransferWindowChrome Chrome);

    internal void ApplyPreviewTheme(Grid source, IReadOnlyDictionary<string, SolidColorBrush> brushes)
    {
        previewThemeSource = source;
        previewThemeBrushes = brushes;
        foreach (var preview in previewWindows.Values)
            preview.Chrome.ApplyTheme(source, brushes);
    }

    void OpenPreviewWindow(string remote)
    {
        if (previewWindows.TryGetValue(remote, out var existing))
        {
            if (existing.Window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
                presenter.Restore();
            existing.Window.Activate();
            return;
        }

        string title = SFTPEntry.DisplayText(remote[(remote.LastIndexOf('/') + 1)..])
            + " · " + SFTPEntry.DisplayText(session.Destination.Alias) + " · " + L("只读", "Read only");
        var window = new Window { Title = title };
        var surface = new Grid { RequestedTheme = dialog.RequestedTheme, Language = dialog.Language };
        var root = new Grid { Padding = new Thickness(12), RowSpacing = 8 };

        root.RowDefinitions.Add(new() { Height = GridLength.Auto });
        root.RowDefinitions.Add(new() { Height = GridLength.Auto });
        root.RowDefinitions.Add(new());
        root.RowDefinitions.Add(new() { Height = GridLength.Auto });

        var find = new Button { Content = L("查找", "Find"), Name = "PreviewFind" };
        ToolTipService.SetToolTip(find, "Ctrl+F");
        var wrap = new ToggleButton { Content = L("自动换行", "Wrap lines"), IsChecked = true, Name = "PreviewWrap" };
        var reload = new Button { Content = L("重载", "Reload") };
        var menu = new MenuFlyout();
        var more = new DropDownButton { Content = L("更多", "More"), Flyout = menu };
        var toolbar = new FlowPanel { Spacing = 8 };
        foreach (var control in new UIElement[] { find, wrap, reload, more }) toolbar.Children.Add(control);
        root.Children.Add(toolbar);

        var query = new TextBox { Name = "PreviewQuery", PlaceholderText = L("查找文本…", "Find text…"), MinWidth = 160, MaxWidth = 360 };
        AutomationProperties.SetName(query, L("查找文本", "Find text"));
        var count = new TextBlock { Name = "PreviewMatchCount", VerticalAlignment = VerticalAlignment.Center };
        var previous = SearchButton("↑", "PreviewPreviousMatch", L("上一处", "Previous match"));
        var next = SearchButton("↓", "PreviewNextMatch", L("下一处", "Next match"));
        var closeSearch = SearchButton("×", "PreviewCloseSearch", L("关闭搜索", "Close search"));
        var searchBar = new FlowPanel { Name = "PreviewSearchBar", Spacing = 8, Visibility = Visibility.Collapsed };
        foreach (var control in new UIElement[] { query, count, previous, next, closeSearch }) searchBar.Children.Add(control);
        Grid.SetRow(searchBar, 1);
        root.Children.Add(searchBar);

        var text = new SFTPPreviewText();
        Grid.SetRow(text, 2);
        root.Children.Add(text);
        var syntax = new SFTPSyntaxPreview(SFTPHighlighter.ForData(journalDirectory), 1, results => text.Apply(results[0]));
        var details = new MenuFlyoutItem { Text = L("文件信息…", "File information…") };
        var copy = new MenuFlyoutItem { Text = L("复制全文", "Copy all text"), IsEnabled = false };
        var download = new MenuFlyoutItem { Text = L("下载…", "Download…") };
        menu.Items.Add(details);
        menu.Items.Add(copy);
        menu.Items.Add(download);
        menu.Items.Add(syntax.LanguageMenu);

        var info = new TextBlock { FontSize = 12, Opacity = .7, TextWrapping = TextWrapping.Wrap };
        var footer = new StackPanel { Spacing = 2, Children = { info, syntax.Status } };
        Grid.SetRow(footer, 3);
        root.Children.Add(footer);
        var chrome = new SFTPTransferWindowChrome(window, ownerWindow, surface, root, title, 780, 740, 640, 560);
        if (previewThemeSource != null && previewThemeBrushes != null)
            chrome.ApplyTheme(previewThemeSource, previewThemeBrushes);
        chrome.Place();

        var cancellation = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        SFTPTextPreview? snapshot = null;
        bool ended = false, reading = false, showingDetails = false;
        int[] matches = [];
        int matchIndex = -1;

        void ShowSearch(bool selectMatch = true)
        {
            searchBar.Visibility = Visibility.Visible;
            query.Focus(FocusState.Programmatic);
            query.SelectAll();
            if (selectMatch && matchIndex < 0) MoveMatch(1);
        }

        void HideSearch()
        {
            searchBar.Visibility = Visibility.Collapsed;
            text.FocusText();
        }

        void UpdateMatchCount()
        {
            previous.IsEnabled = next.IsEnabled = matches.Length > 0;
            count.Text = query.Text.Length == 0 ? "" : matches.Length == 0
                ? L("无匹配", "No matches") : $"{matchIndex + 1}/{matches.Length}";
        }

        void MoveMatch(int direction)
        {
            if (matches.Length == 0) return;
            matchIndex = matchIndex < 0 ? (direction > 0 ? 0 : matches.Length - 1) :
                (matchIndex + direction + matches.Length) % matches.Length;
            text.RevealMatch(matches[matchIndex], query.Text.Length);
            UpdateMatchCount();
        }

        void RefreshMatches()
        {
            matches = text.Matches(query.Text);
            matchIndex = -1;
            if (searchBar.Visibility == Visibility.Visible) MoveMatch(1);
            UpdateMatchCount();
        }

        async Task Load()
        {
            if (ended || reading) return;
            reading = true;
            reload.IsEnabled = false;
            info.Text = L("正在读取…", "Loading…");
            try
            {
                var result = await session.PreviewTextAsync(remote, cancellation.Token);
                if (ended) return;
                text.SetText(result.Text);
                snapshot = result;
                copy.IsEnabled = true;
                syntax.SetDocument(0, remote, result.Text);
                RefreshMatches();
                info.Text = L("只读快照", "Read-only snapshot");
            }
            catch (Exception ex) { if (!ended) info.Text = ex.Message; }
            finally
            {
                reading = false;
                if (!ended) reload.IsEnabled = true;
            }
        }

        find.Click += (_, _) => ShowSearch();
        wrap.Checked += (_, _) => text.SetWrap(true);
        wrap.Unchecked += (_, _) => text.SetWrap(false);
        reload.Click += async (_, _) => await Load();
        query.TextChanged += (_, _) => RefreshMatches();
        previous.Click += (_, _) => MoveMatch(-1);
        next.Click += (_, _) => MoveMatch(1);
        closeSearch.Click += (_, _) => HideSearch();
        UpdateMatchCount();
        root.Loaded += (_, _) => find.Focus(FocusState.Programmatic);
        surface.PreviewKeyDown += (_, e) =>
        {
            bool ctrl = KeyDown(VirtualKey.Control), shift = KeyDown(VirtualKey.Shift), alt = KeyDown(VirtualKey.Menu);
            if (e.Key == VirtualKey.F && ctrl && !shift && !alt) ShowSearch();
            else if (e.Key == VirtualKey.Escape && !showingDetails && searchBar.Visibility == Visibility.Visible) HideSearch();
            else if (e.Key == VirtualKey.Enter && query.FocusState != FocusState.Unfocused && !ctrl && !alt)
                MoveMatch(shift ? -1 : 1);
            else if (e.Key == VirtualKey.F3 && !ctrl && !alt)
            {
                if (searchBar.Visibility != Visibility.Visible) ShowSearch(selectMatch: false);
                MoveMatch(shift ? -1 : 1);
            }
            else return;
            e.Handled = true;
        };

        details.Click += async (_, _) =>
        {
            if (showingDetails) return;
            showingDetails = true;
            try
            {
                var fields = new StackPanel { Spacing = 8 };
                fields.Children.Add(Information(session.FileEndpointLabel));
                fields.Children.Add(Information(SFTPEntry.DisplayText(remote)));
                if (snapshot is {} loaded)
                    fields.Children.Add(Information($"{loaded.Encoding} · {loaded.Bytes:N0} B"));
                await new ContentDialog
                {
                    XamlRoot = root.XamlRoot, RequestedTheme = surface.RequestedTheme,
                    Title = L("文件信息", "File information"), CloseButtonText = L("完成", "Done"),
                    Content = new ScrollViewer { Content = fields }
                }.ShowAsync();
            }
            finally { showingDetails = false; }
        };
        copy.Click += (_, _) => text.CopyText();
        download.Click += async (_, _) =>
        {
            try
            {
                string? target = SFTPSavePicker.Choose(WinRT.Interop.WindowNative.GetWindowHandle(window), remote.Split('/').Last());
                if (target == null || ended) return;
                await queue.EnqueueSelectionsAsync(false, [new(target, remote)], L("预览下载", "Preview download"));
                if (!ended) info.Text = L("下载完成", "Download completed");
            }
            catch (Exception ex) { if (!ended) info.Text = ex.Message; }
        };

        window.Closed += (_, _) =>
        {
            ended = true;
            chrome.Dispose();
            syntax.Dispose();
            cancellation.Cancel();
            cancellation.Dispose();
            previewWindows.Remove(remote);
        };
        previewWindows.Add(remote, new(window, chrome));
        AccessibleUI.Prepare(surface);
        chrome.BeforeShow();
        window.Activate();
        syntax.Attach();
        PreviewObserver?.Invoke(window);
        _ = Load();
    }

    static Button SearchButton(string glyph, string name, string label)
    {
        var button = new Button { Content = glyph, Name = name };
        AutomationProperties.SetName(button, label);
        ToolTipService.SetToolTip(button, label);
        return button;
    }

    static TextBlock Information(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true
    };
}
