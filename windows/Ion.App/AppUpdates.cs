using System.Diagnostics;
using Ion.Updates;
using Microsoft.UI.Xaml.Controls;

namespace Ion.App;

public partial class App
{
    DownloadedUpdate? pendingUpdate;
    bool checkingUpdate;

    async Task CheckForUpdates()
    {
        if (checkingUpdate || dialogOpen || closing) return;
        try { UpdateHandoff.EnsureSeparateData(AppContext.BaseDirectory, paths.Data); UpdateArchive.ValidateInstallation(AppContext.BaseDirectory); }
        catch (Exception error) { ShowError(error.Message); return; }
        checkingUpdate = true;
        using var cancellation = new CancellationTokenSource();
        var status = new TextBlock { Text = T("正在检查并下载更新…", "Checking and downloading updates…"), TextWrapping = Microsoft.UI.Xaml.TextWrapping.Wrap };
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.RequestedTheme,
            Title = T("软件更新", "Software update"), Content = status,
            CloseButtonText = T("取消", "Cancel"), DefaultButton = ContentDialogButton.Close
        };
        DownloadedUpdate? update = null;
        dialogOpen = true;
        try
        {
            var showing = dialog.ShowAsync();
            dialog.Closed += (_, _) => cancellation.Cancel();
            try
            {
                var version = typeof(App).Assembly.GetName().Version ?? new Version(0, 0, 0, 0);
                update = await ReleaseUpdate.Download(version, new Progress<double>(value => status.Text = T("下载更新：", "Downloading update: ") + value.ToString("P0")), cancellation.Token);
                status.Text = update == null ? T("当前已是最新版本。", "You are up to date.") :
                    T("更新已下载并验证：", "Update downloaded and verified: ") + update.Manifest.Version + "\n" +
                    T("安装将关闭所有终端会话并停止文件任务，随后重新启动 Ion。", "Installing closes terminal sessions and stops file tasks, then restarts Ion.");
                if (update != null) dialog.PrimaryButtonText = T("退出并安装", "Quit and install");
            }
            catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
            { status.Text = T("更新请求超时，请重试。", "The update request timed out. Please retry."); }
            catch (OperationCanceledException) { }
            catch (Exception error) { status.Text = T("更新失败：", "Update failed: ") + error.Message; }
            dialog.CloseButtonText = T("关闭", "Close");
            var result = await showing;
            dialogOpen = false;
            if (update != null)
            {
                if (result == ContentDialogResult.Primary)
                {
                    pendingUpdate = update;
                    await CloseWindow();
                    // A cancelled close must never leave a deferred installer armed.
                    pendingUpdate = null;
                }
            }
        }
        catch (Exception error) { pendingUpdate = null; ShowError(T("更新失败：", "Update failed: ") + error.Message); }
        finally
        {
            pendingUpdate = null;
            if (update != null && !closeApproved)
            {
                try { Directory.Delete(update.Directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
            checkingUpdate = false; dialogOpen = false;
        }
    }

    async Task StartPendingUpdate()
    {
        var update = pendingUpdate!;
        var helper = Path.Combine(AppContext.BaseDirectory, "updater");
        var stagedHelper = Path.Combine(update.Directory, "helper");
        Directory.CreateDirectory(stagedHelper);
        foreach (var file in Directory.GetFiles(helper, "*", SearchOption.AllDirectories))
        {
            var destination = Path.Combine(stagedHelper, Path.GetRelativePath(helper, file));
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.Copy(file, destination);
        }
        var start = new ProcessStartInfo(Path.Combine(stagedHelper, "Ion.Updater.exe")) { UseShellExecute = false };
        start.ArgumentList.Add(update.Directory);
        start.ArgumentList.Add(Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory));
        start.ArgumentList.Add(Environment.ProcessId.ToString());
        start.ArgumentList.Add(paths.Data);
        start.ArgumentList.Add(Process.GetCurrentProcess().StartTime.ToUniversalTime().Ticks.ToString());
        using var process = Process.Start(start) ?? throw new IOException("Could not start update installer.");
        await UpdateHandoff.WaitForReady(process, update.Directory, CancellationToken.None);
        File.WriteAllText(Path.Combine(update.Directory, "proceed"), "install");
    }
}
