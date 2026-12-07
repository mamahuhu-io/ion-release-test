using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.UI;
using static Ion.Platform.UILanguage;

namespace Ion.App;

sealed class SFTPSyntaxPreview : IDisposable
{
    readonly SFTPHighlighter store;
    readonly MenuFlyoutSubItem language = new() { Text = L("高亮语言", "Highlighting language") };
    internal TextBlock Status { get; } = new() { FontSize = 12, Opacity = .7, TextTrimming = TextTrimming.CharacterEllipsis, Visibility = Visibility.Collapsed };
    internal MenuFlyoutSubItem LanguageMenu => language;
    readonly Action<SFTPHighlightResult?[]> apply;
    readonly (string Path, string Text)?[] sources;
    CancellationTokenSource? request;
    SFTPHighlightInfo? info;
    bool attached;
    string choice = "auto";

    public SFTPSyntaxPreview(SFTPHighlighter store, int documents, Action<SFTPHighlightResult?[]> apply)
    {
        this.store = store;
        this.apply = apply;
        sources = new (string, string)?[documents];
        language.Visibility = Visibility.Collapsed;
    }

    void SetStatus(string message)
    {
        Status.Text = message;
        Status.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        ToolTipService.SetToolTip(Status, message.Length == 0 ? null : message);
    }

    void UpdateLanguages(SFTPHighlightInfo capabilities)
    {
        var options = new List<SFTPHighlightLanguage>
        {
            new("", L("纯文本", "Plain text")),
            new("auto", L("自动识别", "Automatic"))
        };
        options.AddRange(capabilities.Languages.OrderBy(x => x.Name, StringComparer.CurrentCultureIgnoreCase));
        if (!options.Any(option => option.Id == choice)) choice = "auto";
        language.Items.Clear();
        foreach (var option in options)
        {
            var item = new RadioMenuFlyoutItem { Text = option.Name, IsChecked = choice == option.Id, GroupName = "PreviewLanguage" };
            item.Click += (_, _) =>
            {
                if (choice == option.Id) return;
                choice = option.Id;
                Refresh();
            };
            language.Items.Add(item);
        }
        language.IsEnabled = true;
    }

    public void Attach()
    {
        if (attached) return;
        attached = true;
        store.Changed += SettingsChanged;
        Refresh();
    }

    public void Dispose()
    {
        if (!attached) return;
        attached = false;
        store.Changed -= SettingsChanged;
        Cancel();
    }

    public void SetDocument(int index, string path, string? text)
    {
        sources[index] = text == null ? null : (path, SFTPHighlighterProtocol.Normalize(text));
        if (attached) Refresh();
    }

    void SettingsChanged()
    {
        info = null;
        Refresh();
    }

    void Cancel()
    {
        request?.Cancel();
        request = null;
    }

    void Refresh()
    {
        Cancel();
        apply(new SFTPHighlightResult?[sources.Length]);
        var state = store.Current;
        if (state?.Enabled != true)
        {
            language.Visibility = Visibility.Collapsed;
            SetStatus("");
            return;
        }
        language.Visibility = Visibility.Visible;
        if (info == null) language.IsEnabled = false;
        var next = new CancellationTokenSource();
        request = next;
        _ = RefreshAsync(state, next);
    }

    async Task RefreshAsync(SFTPHighlighter.State state, CancellationTokenSource next)
    {
        try
        {
            SetStatus(L("正在分析文本…", "Analyzing text…"));
            var capabilities = info ?? await store.InfoAsync(state, next.Token);
            if (next != request) return;
            if (info == null)
            {
                info = capabilities;
                UpdateLanguages(capabilities);
            }
            if (choice.Length == 0 || sources.All(x => x == null))
            {
                SetStatus("");
                return;
            }

            async Task<SFTPHighlightResult?> Highlight((string Path, string Text)? source)
            {
                if (source is not {} document) return null;
                try { return await store.HighlightAsync(state, capabilities, document.Text, document.Path, choice, next.Token); }
                catch (OperationCanceledException) when (next.IsCancellationRequested) { throw; }
                catch (Exception) { return new("error", null, []); }
            }

            var results = await Task.WhenAll(sources.Select(Highlight));
            if (next != request) return;
            apply(results);
            var descriptions = results.Where(x => x != null).Select(x => x!.Status switch
            {
                "ok" => capabilities.Languages.First(item => item.Id == x.Language).Name,
                "unsupported_language" => L("未识别语言，显示纯文本", "Language not detected. Showing plain text."),
                "too_large" => L("超出高亮大小限制，显示纯文本", "Highlighting size limit exceeded. Showing plain text."),
                "budget_exceeded" => L("高亮超时，显示纯文本", "Highlighting timed out. Showing plain text."),
                _ => L("高亮失败，显示纯文本", "Highlighting failed. Showing plain text.")
            }).Distinct();
            SetStatus(string.Join(" · ", descriptions));
        }
        catch (OperationCanceledException) when (next.IsCancellationRequested) { }
        catch (Exception)
        {
            if (next == request) SetStatus(L("高亮扩展无法运行，请在设置中检查。", "The highlighter could not run. Check the extension in Settings."));
        }
        finally
        {
            if (next == request) request = null;
            next.Dispose();
        }
    }

    public static Color? ColorFor(string role, ElementTheme theme)
    {
        bool dark = theme == ElementTheme.Dark;
        return role switch
        {
            "keyword" => dark ? Microsoft.UI.Colors.HotPink : Color.FromArgb(255, 152, 32, 89),
            "string" => dark ? Microsoft.UI.Colors.LightGreen : Color.FromArgb(255, 33, 100, 53),
            "number" => dark ? Microsoft.UI.Colors.Orange : Color.FromArgb(255, 143, 68, 11),
            "comment" => dark ? Microsoft.UI.Colors.LightGray : Color.FromArgb(255, 82, 88, 97),
            "property" => dark ? Microsoft.UI.Colors.Turquoise : Color.FromArgb(255, 17, 95, 107),
            "function" => dark ? Microsoft.UI.Colors.LightSkyBlue : Color.FromArgb(255, 20, 69, 147),
            "type" or "tag" => dark ? Microsoft.UI.Colors.Plum : Color.FromArgb(255, 110, 46, 159),
            _ => null
        };
    }
}
