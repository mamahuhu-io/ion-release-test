using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using static Ion.Platform.UILanguage;

namespace Ion.App;

sealed partial class SettingsWindow
{
    void BuildHighlighter(StackPanel group)
    {
        var extension = SFTPHighlighter.ForData(paths.Data);
        var summary = new TextBlock { TextWrapping = TextWrapping.Wrap };
        var select = new Button { Content = L("选择扩展…", "Choose extension…"), IsEnabled = !readOnly };
        var enable = new Button();
        var remove = new Button { Content = L("移除", "Remove") };
        void Render()
        {
            var current = extension.Current;
            summary.Text = current == null ? L("纯文本预览", "Plain-text preview")
                : current.Executable + " · " + (current.Enabled ? L("已启用", "Enabled") : L("已停用", "Disabled"));
            enable.Content = current?.Enabled == true ? L("停用", "Disable") : L("启用", "Enable");
            enable.IsEnabled = remove.IsEnabled = current != null && !readOnly;
        }
        Render();
        var actions = new FlowPanel { Spacing = 8 };
        actions.Children.Add(select);
        actions.Children.Add(enable);
        actions.Children.Add(remove);
        group.Children.Add(new StackPanel { Spacing = 8, Padding = new Thickness(0, 12, 0, 12), Children = { summary, actions } });

        void Update(Action action)
        {
            if (busy || presenting || closed) return;
            try { action(); Render(); }
            catch (Exception) { Report(L("无法保存高亮扩展设置。", "Could not save highlighter settings.")); }
        }

        enable.Click += (_, _) => Update(() => extension.Enable(extension.Current?.Enabled != true));
        remove.Click += (_, _) => Update(extension.Remove);
        select.Click += async (_, _) =>
        {
            if (busy || presenting || closed) return;
            presenting = true;
            pickerState(true);
            SFTPHighlighter.Candidate? candidate = null;
            try
            {
                var picker = new FileOpenPicker();
                WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(window));
                picker.FileTypeFilter.Add(".exe");
                var file = await picker.PickSingleFileAsync();
                if (closed || file == null) return;

                candidate = await extension.StageAsync(file.Path);
                if (closed) return;
                var details = new StackPanel { Spacing = 8 };
                details.Children.Add(Text(L("仅信任来源可靠的扩展。可执行文件及同目录 DLL 将以当前用户权限在本机运行。启用后扩展会收到预览文本。", "Trust extensions from sources you recognize. The executable and its DLLs run locally with your user permissions. The extension receives preview text when enabled."), true));
                details.Children.Add(new TextBlock { Text = candidate.OriginalPath, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
                details.Children.Add(new TextBlock
                {
                    Text = "SHA-256 · " + candidate.State.Files[candidate.State.Executable],
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true
                });
                var confirmation = SFTPWorkflowUI.Dialog(surface.XamlRoot, surface.RequestedTheme,
                    L("信任高亮扩展？", "Trust this highlighter?"), details, L("信任并测试", "Trust and test"));
                if (await confirmation.ShowAsync() != ContentDialogResult.Primary || closed) return;

                summary.Text = L("正在测试扩展…", "Testing extension…");
                var info = await extension.TestAsync(candidate, CancellationToken.None);
                if (closed) return;
                extension.Install(candidate);
                candidate = null;
                Render();
                Report(info.Name + " " + info.Version + " · " + F($"{info.Languages.Count} 种语言", $"{info.Languages.Count} languages"));
            }
            catch (Exception)
            {
                if (!closed)
                {
                    Render();
                    Report(L("无法验证扩展。请检查程序、运行时依赖和协议版本。", "Could not verify the extension. Check the executable, its runtime dependencies and the protocol version."));
                }
            }
            finally
            {
                if (candidate != null) extension.Discard(candidate);
                presenting = false;
                pickerState(false);
            }
        };
    }
}
