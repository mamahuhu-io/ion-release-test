using Ion.Platform;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace Ion.App;

// One read-only editor keeps the same selection, layout and viewport in both modes.
// RichEdit uses one UTF-16 position per paragraph break. The snapshot may use CRLF.
sealed class SFTPPreviewText : Grid
{
    readonly RichEditBox editor = new()
    {
        IsReadOnly = true, TextWrapping = TextWrapping.Wrap, Name = "PreviewBody",
        FontFamily = new("Cascadia Mono"), FontSize = 13
    };
    string original = "", normalized = "";
    int[] positions = [0];
    SFTPHighlightResult? syntax;
    bool colored;

    public SFTPPreviewText()
    {
        ScrollViewer.SetHorizontalScrollBarVisibility(editor, ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollBarVisibility(editor, ScrollBarVisibility.Auto);
        Children.Add(editor);
        editor.SelectionHighlightColorWhenNotFocused =
            new SolidColorBrush(Windows.UI.Color.FromArgb(115, 87, 145, 220));
        editor.ActualThemeChanged += (_, _) => Apply(syntax);
        editor.CopyingToClipboard += (_, args) =>
        {
            var selection = editor.TextDocument.Selection;
            int start = positions[Math.Clamp(selection.StartPosition, 0, normalized.Length)];
            int end = positions[Math.Clamp(selection.EndPosition, 0, normalized.Length)];
            if (end <= start) return;
            args.Handled = true;
            Copy(original[start..end]);
        };
    }

    public void SetText(string text)
    {
        normalized = SFTPHighlighterProtocol.Normalize(text);
        original = text;
        positions = new int[normalized.Length + 1];
        int offset = 0;
        for (int index = 0; index < normalized.Length; index++)
        {
            positions[index] = offset;
            offset += text[offset] == '\r' && offset + 1 < text.Length && text[offset + 1] == '\n' ? 2 : 1;
        }
        positions[^1] = offset;
        EditDocument(() => editor.TextDocument.SetText(TextSetOptions.None, normalized.Replace('\n', '\r')));
        colored = false;
        syntax = null;
    }

    public void SetWrap(bool wrap)
    {
        editor.TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap;
        ScrollViewer.SetHorizontalScrollBarVisibility(editor, wrap ? ScrollBarVisibility.Disabled : ScrollBarVisibility.Auto);
    }

    public void FocusText() => editor.Focus(FocusState.Programmatic);

    public void CopyText() => Copy(original);

    static void Copy(string text)
    {
        var data = new DataPackage();
        data.SetText(text);
        Clipboard.SetContent(data);
    }

    public int[] Matches(string query)
    {
        if (query.Length == 0) return [];
        var matches = new List<int>();
        for (int offset = 0; offset <= normalized.Length - query.Length;)
        {
            int match = normalized.IndexOf(query, offset, StringComparison.OrdinalIgnoreCase);
            if (match < 0) break;
            matches.Add(match);
            offset = match + query.Length;
        }
        return matches.ToArray();
    }

    public void RevealMatch(int offset, int length)
    {
        var selection = editor.TextDocument.Selection;
        selection.SetRange(offset, offset + length);
        selection.ScrollIntoView(PointOptions.Start);
    }

    public void Apply(SFTPHighlightResult? result)
    {
        syntax = result;
        bool hasSyntax = result?.Spans.Count is > 0;
        if ((!hasSyntax && !colored) || normalized.Length == 0) return;

        var document = editor.TextDocument;
        int start = document.Selection.StartPosition, end = document.Selection.EndPosition;
        var viewport = FindViewport(editor);
        double? horizontal = viewport?.HorizontalOffset, vertical = viewport?.VerticalOffset;
        EditDocument(() =>
        {
            if (colored)
                document.GetRange(0, normalized.Length).CharacterFormat.ForegroundColor =
                    document.GetDefaultCharacterFormat().ForegroundColor;
            if (!hasSyntax) return;
            foreach (var span in result!.Spans)
                if (SFTPSyntaxPreview.ColorFor(span.Role, editor.ActualTheme) is {} color)
                    document.GetRange(span.Start, span.End).CharacterFormat.ForegroundColor = color;
        });
        colored = hasSyntax;
        document.Selection.SetRange(start, end);
        viewport?.ChangeView(horizontal, vertical, null, disableAnimation: true);
    }

    void EditDocument(Action edit)
    {
        var document = editor.TextDocument;
        document.BatchDisplayUpdates();
        try
        {
            editor.IsReadOnly = false;
            edit();
        }
        finally
        {
            editor.IsReadOnly = true;
            document.ApplyDisplayUpdates();
        }
    }

    static ScrollViewer? FindViewport(DependencyObject element)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(element); i++)
        {
            var child = VisualTreeHelper.GetChild(element, i);
            if (child is ScrollViewer viewport) return viewport;
            if (FindViewport(child) is {} nested) return nested;
        }
        return null;
    }
}
