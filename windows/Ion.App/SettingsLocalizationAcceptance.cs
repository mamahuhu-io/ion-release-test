using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace Ion.App;

sealed partial class SettingsWindow
{
    internal async Task<double> CheckLocalizedLayout(Func<Window, string, Task> capture, Action<string> log)
    {
        for (int size = 0; size < 2; size++)
        {
            ResizeAcceptance(size == 0 ? 1000 : 760, size == 0 ? 720 : 520);
            for (int page = 0; page < pages.Count; page++)
            {
                Select(page);
                await Task.Delay(100);
                var scroll = (ScrollViewer)pages[page];
                if (scroll.ScrollableWidth >= 1 || scroll.ViewportWidth <= 0)
                {
                    string bounds = $"section={page} size={size} viewport={scroll.ViewportWidth:F2} extent={scroll.ExtentWidth:F2}";
                    await Task.Delay(400);
                    log($"{bounds}; settled viewport={scroll.ViewportWidth:F2} extent={scroll.ExtentWidth:F2}");
                    if (scroll.ScrollableWidth >= 1 || scroll.ViewportWidth <= 0)
                    {
                        await capture(window, $"st4-overflow-{size}-{page}.png");
                        throw new InvalidOperationException($"Horizontal overflow in settings ({bounds}).");
                    }
                }
                foreach (var button in new[] { save, reload, reset })
                {
                    if (button.Visibility == Visibility.Collapsed) continue;
                    Point left = button.TransformToVisual(surface).TransformPoint(new Point(0, 0));
                    if (button.ActualWidth <= 0 || left.X < -1 || left.X + button.ActualWidth > surface.ActualWidth + 1)
                        throw new InvalidOperationException($"Unreachable settings action in section {page} at size {size}.");
                }
            }
            Select(0);
            await capture(window, $"st4-settings-{size}.png");
        }
        return surface.XamlRoot.RasterizationScale;
    }
}

public partial class App
{
    async Task SettingsLocalizationAcceptance()
    {
        try
        {
            var original = CurrentWorkspace!.Active;
            if (UILanguage.Current != settings.Language)
                throw new InvalidOperationException("Startup did not use the requested language.");
            string dividerName = T("调整文件面板宽度，左右方向键", "Resize files with Left and Right arrow keys");
            if (AutomationProperties.GetName(shell.Divider) != dividerName)
                throw new InvalidOperationException("Workbench was created before language selection.");
            const string example = "QA server {0} 中文";
            var notice = new SSHConnectionIssue("dns", example);
            if (!notice.Message(UILanguage.Current).Contains(example, StringComparison.Ordinal))
                throw new InvalidOperationException("Localized SSH error lost its host argument.");
            await ShowSettings();
            var settingsEditor = settingsWindow ?? throw new InvalidOperationException("Settings window failed to open.");
            double scale = await settingsEditor.CheckLocalizedLayout(CaptureSyncPreview, detail => paths.Log("st4-layout-settled", new { detail }));
            settingsEditor.ClosePermanently();
            await ShowSettings();
            if (settingsWindow is null || !ReferenceEquals(original, CurrentWorkspace!.Active) || !original.Running)
                throw new InvalidOperationException("Reopening localized settings interrupted the terminal.");
            settingsWindow.ClosePermanently();
            paths.Log("st4-acceptance", new { passed = true, language = UILanguage.Current, scale });
        }
        catch (Exception error)
        {
            settingsWindow?.ClosePermanently();
            paths.Log("st4-acceptance", new { passed = false, language = UILanguage.Current, error = error.ToString() });
        }
        finally
        {
            closeApproved = true;
            window.Close();
        }
    }
}
