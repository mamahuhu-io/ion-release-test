using System.Diagnostics;
using Ion.Updates;

static class UpdateHandoffChecks
{
    public static async Task<int> Run()
    {
        int checks = 0;
        var root = Path.Combine(Path.GetTempPath(), "ion-handoff-tests-" + Guid.NewGuid()); Directory.CreateDirectory(root);
        void Reject(Action action, Type expected)
        {
            try { action(); } catch (Exception e) when (expected.IsAssignableFrom(e.GetType())) { checks++; return; }
            throw new Exception("Missing handoff rejection: " + expected.Name);
        }
        Process Child(string acknowledgement, string mode)
        {
            var info = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false };
            info.ArgumentList.Add("--startup-fixture"); info.ArgumentList.Add(acknowledgement); info.ArgumentList.Add(mode);
            return Process.Start(info)!;
        }
        try
        {
            UpdateHandoff.EnsureSeparateData(Path.Combine(root, "app"), Path.Combine(root, "data")); checks++;
            Reject(() => UpdateHandoff.EnsureSeparateData(root, Path.Combine(root, "data")), typeof(InvalidDataException));
            Reject(() => UpdateHandoff.EnsureSeparateData(Path.Combine(root, "app"), root), typeof(InvalidDataException));
            Reject(() => UpdateHandoff.SignalStartup(["--update-ready-file", Path.Combine(root, "unrelated.txt")]), typeof(InvalidDataException));
            foreach (var mode in new[] { "healthy", "exit", "hang" })
            {
                var ack = Path.Combine(Path.GetTempPath(), "Ion-restarted-" + Guid.NewGuid().ToString("N") + ".ready");
                using var child = Child(ack, mode);
                try
                {
                    // Allow cold .NET startup on hosted Windows runners; keep the deliberate hang deadline short.
                    if (mode == "healthy") { UpdateHandoff.WaitForStartup(child, ack, TimeSpan.FromSeconds(30)); checks++; }
                    else Reject(() => UpdateHandoff.WaitForStartup(child, ack, mode == "exit" ? TimeSpan.FromSeconds(30) : TimeSpan.FromMilliseconds(500)), mode == "exit" ? typeof(IOException) : typeof(TimeoutException));
                    if (File.Exists(ack)) throw new Exception("Startup acknowledgement not removed"); checks++;
                }
                finally { if (!child.HasExited) { child.Kill(entireProcessTree: true); child.WaitForExit(); } File.Delete(ack); }
            }
            using var helper = Child("unused", "hang");
            try
            {
                File.WriteAllText(Path.Combine(root, "ready"), "ready");
                await UpdateHandoff.WaitForReady(helper, root, CancellationToken.None); checks++;
                File.Delete(Path.Combine(root, "ready"));
                using var cancellation = new CancellationTokenSource(); cancellation.Cancel();
                try { await UpdateHandoff.WaitForReady(helper, root, cancellation.Token); throw new Exception("Cancelled handoff continued"); }
                catch (OperationCanceledException) { if (!File.Exists(Path.Combine(root, "cancel"))) throw new Exception("Missing cancellation marker"); checks++; }
            }
            finally { if (!helper.HasExited) { helper.Kill(entireProcessTree: true); helper.WaitForExit(); } }
        }
        finally { Directory.Delete(root, true); }
        return checks;
    }
}
