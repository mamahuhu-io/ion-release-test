using System.Diagnostics;
using Ion.Updates;
using Microsoft.UI.Xaml.Controls;

namespace Ion.App;

public partial class App
{
    DownloadedUpdate? pendingUpdate, readyUpdate;
    AvailableUpdate? availableUpdate;
    UpdateWindow? updateWindow;
    CancellationTokenSource? updateCancellation;
    readonly CancellationTokenSource updateLifetime = new();
    bool checkingUpdate, restoringUpdate, installingUpdate;
    string updateStatus = "";
    double? updatePercent;
    string UpdateCachePath => UpdateCache.ForInstallation(paths.Data, AppContext.BaseDirectory);
    Version CurrentUpdateVersion => typeof(App).Assembly.GetName().Version ?? new Version(0, 0, 0, 0);

    Task CheckForUpdates()
    {
        if (closing) return Task.CompletedTask;
        if (updateWindow == null)
        {
            updateWindow = new(window, () => _ = UpdateAction(), () => updateCancellation?.Cancel(), () => updateWindow = null);
            updateWindow.ApplyTheme(root, chromeBrushes);
        }
        RenderUpdate(); updateWindow.Show();
        if (!checkingUpdate && !restoringUpdate && availableUpdate == null && readyUpdate == null) _ = CheckUpdate(false);
        return Task.CompletedTask;
    }

    void RenderUpdate()
    {
        var manifest = readyUpdate?.Manifest ?? availableUpdate?.Manifest;
        Uri? notes = manifest == null ? (ReleaseUpdate.Configured ? new($"https://github.com/{ReleaseUpdate.Repository}/releases/latest") : null) : new($"https://github.com/{manifest.Repository}/releases/tag/v{Version.Parse(manifest.Version).ToString(3)}");
        var action = readyUpdate != null ? T("重启并更新", "Restart and update") : availableUpdate != null ? T("下载更新", "Download update") : T("重新检查", "Check again");
        var text = T("当前版本：", "Current version: ") + CurrentUpdateVersion + "\n" + updateStatus;
        updateWindow?.Render(text, action, checkingUpdate || restoringUpdate || installingUpdate, updateCancellation != null, readyUpdate != null, updatePercent, notes);
    }

    void UpdateNotice(string text)
    {
        if (closing) return;
        shell.Updates.Message = text; shell.Updates.IsOpen = true;
    }

    async Task InitializeUpdates()
    {
        if (!ReleaseUpdate.Configured || !File.Exists(Path.Combine(AppContext.BaseDirectory, "ion-installation.json"))) return;
        restoringUpdate = true;
        try
        {
            updateStatus = T("正在检查已下载的更新…", "Checking downloaded updates…"); RenderUpdate();
            readyUpdate = await Task.Run(() => UpdateCache.Restore(UpdateCachePath, CurrentUpdateVersion,
                ReleaseUpdate.Repository, ReleaseUpdate.PublicKey, ReleaseUpdate.Architecture), updateLifetime.Token);
            if (readyUpdate != null)
            {
                updateStatus = ReadyUpdateText(); RenderUpdate();
                UpdateNotice(T("更新已就绪，可稍后重启安装。", "An update is ready. Restart to install when convenient."));
            }
        }
        catch (Exception error) { paths.Log("update-cache", new { error = error.Message }); }
        finally
        {
            restoringUpdate = false;
            if (readyUpdate == null) updateStatus = T("可以检查新版本。", "Ready to check for updates.");
            RenderUpdate();
        }
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(10), updateLifetime.Token);
            if (settings.AutomaticallyCheckForUpdates && readyUpdate == null && availableUpdate == null && !checkingUpdate && !closing)
                await CheckUpdate(true);
        }
        catch (OperationCanceledException) { }
    }

    async Task CheckUpdate(bool automatic)
    {
        if (checkingUpdate || restoringUpdate || closing) return;
        if (!ReleaseUpdate.Configured)
        {
            updateStatus = T("此构建不支持在线更新。", "Online updates are unavailable in this build.");
            RenderUpdate();
            return;
        }
        checkingUpdate = true; updatePercent = null;
        using var cancellation = CancellationTokenSource.CreateLinkedTokenSource(updateLifetime.Token);
        updateCancellation = cancellation;
        updateStatus = T("正在检查新版本…", "Checking for a new version…"); RenderUpdate();
        try
        {
            availableUpdate = await ReleaseUpdate.Check(CurrentUpdateVersion, cancellation.Token);
            updateStatus = availableUpdate == null ? T("当前已是最新版本。", "You are up to date.") :
                T("发现新版本：", "New version: ") + availableUpdate.Manifest.Version + "\n" +
                T("下载大小：", "Download size: ") + Megabytes(availableUpdate.Manifest.Size) + " MB";
            if (availableUpdate != null) UpdateNotice(updateStatus);
        }
        catch (OperationCanceledException) { updateStatus = cancellation.IsCancellationRequested ? T("检查已取消。", "Check cancelled.") : T("检查超时，请检查网络后重试。", "Check timed out. Check your network and retry."); }
        catch (Exception error)
        {
            updateStatus = T("检查失败：", "Check failed: ") + error.Message;
            paths.Log("update-check", new { automatic, error = error.ToString() });
        }
        finally { checkingUpdate = false; updateCancellation = null; RenderUpdate(); }
    }

    static string Megabytes(double bytes) => (bytes / (1024 * 1024)).ToString("F1");
    string ReadyUpdateText() => T("更新已下载并验证：", "Update downloaded and verified: ") + readyUpdate!.Manifest.Version + "\n" +
        T("安装将结束终端和 SSH 会话、停止文件任务，然后重启 Ion。你可以稍后安装。", "Installing ends terminal and SSH sessions, stops file tasks, then restarts Ion. You can install later.");

    async Task UpdateAction()
    {
        if (checkingUpdate || restoringUpdate || installingUpdate || closing) return;
        if (readyUpdate != null) { await InstallReadyUpdate(); return; }
        if (availableUpdate == null) { await CheckUpdate(false); return; }
        checkingUpdate = true; updatePercent = null;
        using var cancellation = CancellationTokenSource.CreateLinkedTokenSource(updateLifetime.Token);
        updateCancellation = cancellation;
        updateStatus = T("正在准备下载…", "Preparing download…"); RenderUpdate();
        DownloadedUpdate? downloaded = null;
        try
        {
            await Task.Run(() => { UpdateHandoff.EnsureSeparateData(AppContext.BaseDirectory, paths.Data); UpdateArchive.ValidateInstallation(AppContext.BaseDirectory); }, cancellation.Token);
            downloaded = await ReleaseUpdate.DownloadAvailable(availableUpdate, new Progress<UpdateProgress>(value =>
            {
                if (!ReferenceEquals(updateCancellation, cancellation) || closing) return;
                updatePercent = value.Phase == UpdatePhase.Downloading ? 100d * value.Bytes / value.Total : null;
                updateStatus = value.Phase == UpdatePhase.Verifying ? T("正在验证更新…", "Verifying update…") :
                    T("正在下载：", "Downloading: ") + (100d * value.Bytes / value.Total).ToString("F0") + "% · " +
                    Megabytes(value.Bytes) + " / " + Megabytes(value.Total) + " MB · " + Megabytes(value.BytesPerSecond) + " MB/s";
                RenderUpdate();
            }), cancellation.Token);
            updateStatus = T("正在保存已验证的更新…", "Saving verified update…"); updatePercent = null; RenderUpdate();
            readyUpdate = await Task.Run(() => UpdateCache.Save(UpdateCachePath, downloaded, cancellation.Token));
            updateStatus = ReadyUpdateText();
            UpdateNotice(T("更新已就绪，点击查看并选择重启安装。", "Update ready. Open updates to restart and install."));
        }
        catch (OperationCanceledException) { updateStatus = cancellation.IsCancellationRequested ? T("下载已取消，可以重新下载。", "Download cancelled. You can download again.") : T("下载超时或长时间没有数据，请检查网络后重试。", "Download timed out or stopped receiving data. Check your network and retry."); }
        catch (Exception error) { paths.Log("update-download", new { error = error.ToString() }); updateStatus = T("下载或验证失败：", "Download or verification failed: ") + error.Message; }
        finally
        {
            if (downloaded != null) try { Directory.Delete(downloaded.Directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            checkingUpdate = false; updateCancellation = null; RenderUpdate();
        }
    }

    async Task InstallReadyUpdate()
    {
        if (dialogOpen) { updateStatus = T("请先关闭或完成主窗口中的对话框。", "Complete or close the dialog in the main window first."); RenderUpdate(); return; }
        installingUpdate = true; updateStatus = T("正在验证并准备安装…", "Verifying and preparing installation…"); updatePercent = null; RenderUpdate();
        try
        {
            // Revalidate persisted bytes immediately before the existing safe-close flow.
            var verified = await Task.Run(() => UpdateCache.Restore(UpdateCachePath, CurrentUpdateVersion,
                ReleaseUpdate.Repository, ReleaseUpdate.PublicKey, ReleaseUpdate.Architecture));
            if (closing || closeApproved) return;
            if (verified == null) { readyUpdate = null; throw new InvalidDataException(T("更新缓存不可用，请重新下载。", "The update cache is unavailable. Download again.")); }
            pendingUpdate = verified;
            await CloseWindow();
            if (!closeApproved) updateStatus = ReadyUpdateText();
        }
        catch (Exception error) { paths.Log("update-install", new { error = error.ToString() }); updateStatus = T("安装准备失败：", "Installation preparation failed: ") + error.Message; }
        finally { pendingUpdate = null; installingUpdate = false; if (!closing) RenderUpdate(); }
    }

    void StopUpdates()
    {
        updateLifetime.Cancel(); updateWindow?.Close();
    }

    async Task StartPendingUpdate()
    {
        var cached = pendingUpdate!;
        var attempt = Path.Combine(Path.GetTempPath(), "Ion-Update-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(attempt);
        await Task.Run(() =>
        {
            foreach (var name in new[] { "manifest.json", "manifest.sig", "update.zip" })
                File.Copy(Path.Combine(cached.Directory, name), Path.Combine(attempt, name));
        });
        var update = new DownloadedUpdate(attempt, cached.Manifest);
        var helper = Path.Combine(AppContext.BaseDirectory, "updater");
        var stagedHelper = Path.Combine(update.Directory, "helper");
        Directory.CreateDirectory(stagedHelper);
        await Task.Run(() =>
        {
            foreach (var file in Directory.GetFiles(helper, "*", SearchOption.AllDirectories))
            {
                var destination = Path.Combine(stagedHelper, Path.GetRelativePath(helper, file));
                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                File.Copy(file, destination);
            }
        });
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
