using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Ion.Platform.UILanguage;

namespace Ion.App;

// Closing this window dismisses the view, not the update operation.
sealed class UpdateWindow
{
    readonly Window window = new() { Title = L("Ion 软件更新", "Ion software update") };
    readonly Grid surface = new();
    readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    readonly ProgressBar progress = new() { Minimum = 0, Maximum = 100 };
    readonly Button later = new();
    readonly Button primary = new(), cancel = new() { Content = L("取消操作", "Cancel operation") };
    readonly HyperlinkButton notes = new() { Content = L("更新说明与手动下载", "Release notes and manual download") };
    readonly SFTPTransferWindowChrome chrome;

    internal UpdateWindow(Window owner, Action action, Action cancelOperation, Action closed)
    {
        var body = new Grid { Padding = new Thickness(24) };
        var stack = new StackPanel { Spacing = 18 };
        stack.Children.Add(new TextBlock { Text = L("软件更新", "Software update"), FontSize = 24 });
        stack.Children.Add(status); stack.Children.Add(progress); stack.Children.Add(notes);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        buttons.Children.Add(primary); buttons.Children.Add(cancel);
        later.Click += (_, _) => window.Close(); buttons.Children.Add(later); stack.Children.Add(buttons);
        stack.Children.Add(new TextBlock { Text = L("关闭此窗口后下载继续。仅在你确认重启时安装更新；设置、连接和凭据保留。", "Downloads continue when this window closes. Updates install only when you confirm a restart; settings, connections and credentials are retained."), TextWrapping = TextWrapping.Wrap, Opacity = .7 });
        body.Children.Add(new ScrollViewer { Content = stack, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
        chrome = new(window, owner, surface, body, window.Title, 660, 430, 520, 360);
        primary.Click += (_, _) => action(); cancel.Click += (_, _) => cancelOperation();
        window.Closed += (_, _) => { chrome.Dispose(); closed(); };
        AccessibleUI.Status(status, L("更新状态", "Update status"));
    }

    internal void Show() { chrome.Place(); chrome.BeforeShow(); window.Activate(); }
    internal void Close() => window.Close();
    internal void ApplyTheme(Grid root, IReadOnlyDictionary<string, SolidColorBrush> brushes) => chrome.ApplyTheme(root, brushes);
    internal void Render(string text, string action, bool busy, bool cancellable, bool ready, double? percent, Uri? releaseNotes)
    {
        later.Content = ready ? L("稍后", "Later") : L("关闭", "Close");
        status.Text = text; primary.Content = action; primary.IsEnabled = !busy;
        cancel.Visibility = busy && cancellable ? Visibility.Visible : Visibility.Collapsed;
        progress.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        progress.IsIndeterminate = percent == null; progress.Value = percent ?? 0;
        notes.NavigateUri = releaseNotes; notes.Visibility = releaseNotes == null ? Visibility.Collapsed : Visibility.Visible;
    }
}
