using System.Diagnostics;
using System.Runtime.InteropServices;
using Ion.NativeBridge;
[assembly: System.Runtime.Versioning.SupportedOSPlatform("windows")]
static class Program
{
    static void Check(bool value, string name) { if (!value) throw new Exception(name); Console.WriteLine("PASS " + name); }
    static string Line(Frame f, int y) => string.Concat(f.Cells.Where(c => c.Y == y).Select(c => c.Text)).TrimEnd();
    static void Main(string[] args)
    {
        if(args.Length==2&&args[0]=="--ssh-experience"){SSHExperienceChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==3&&args[0]=="--sv4-sync"){SV4SyncChecks.Run(int.Parse(args[1]),args[2]).GetAwaiter().GetResult();return;}
        if(args.Length==2&&args[0]=="--sv3-security"){SSHVaultSecurityChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2&&args[0]=="--ssh-external-organization"){SSHExternalOrganizationChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==1&&args[0]=="--sftp-text-comparison"){SFTPTextComparisonChecks.Run();return;}
        if (args is ["--sftp-highlighter", var fixtures]) { SFTPHighlighterChecks.Run(fixtures); return; }
        if(args.Length==2&&args[0]=="--sftp-sync-root"){SFTPSyncRootChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2&&args[0]=="--sftp-sync-paths"){SFTPSyncUnifiedChecks.Paths(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2&&args[0]=="--sftp-sync-unified"){SFTPSyncUnifiedChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if (args is ["--conpty-size"])
        {
            Console.WriteLine($"ION_PTY_SIZE_{Console.WindowWidth}x{Console.WindowHeight}");
            return;
        }
        if(args.FirstOrDefault()=="--p2-native-echo"){Console.Write(System.Text.Json.JsonSerializer.Serialize(args.Skip(1)));Environment.ExitCode=17;return;}
        if(args.FirstOrDefault()=="--p2-native-stdin"){Console.OpenStandardInput().CopyTo(Console.OpenStandardOutput());Environment.ExitCode=19;return;}
        if(string.Equals(Path.GetFileName(Environment.ProcessPath),"ssh.exe",StringComparison.OrdinalIgnoreCase)){Console.Write(System.Text.Json.JsonSerializer.Serialize(args));Environment.ExitCode=17;return;}
        if(args.Length==2 && args[0]=="--terminal-preferences"){TerminalPreferencesChecks.Run(args[1]);return;}
        if(args.Length==2 && args[0]=="--settings-draft"){SettingsDraftChecks.Run(args[1]);return;}
        if(args.Length==2 && args[0]=="--localization"){LocalizationChecks.Run(args[1]);return;}
        if(args.Length==1 && args[0]=="--settings-only"){SettingsChecks.Run();return;}
        if(args.Length==1 && args[0]=="--display-text"){DisplayTextChecks.Run();return;}
        if(args.Length==4 && args[0]=="--ssh-directory-fallback"){SSHBridgeTerminalChecks.RunFallback(int.Parse(args[1]),args[2],args[3]).GetAwaiter().GetResult();return;}
        if(args.Length==4 && args[0]=="--ssh-bridge-terminal"){SSHBridgeTerminalChecks.Run(int.Parse(args[1]),args[2],args[3]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--sftp-alignment"){SFTPAlignmentChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--ssh-import-plan"){SSHImportPlanChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--ssh-host-edit"){SSHHostEditingChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--ssh-catalog"){SSHCatalogChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--sftp-workflows"){SFTPWorkflowChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--sftp-center-flow"){SFTPTaskRegistryFlowChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==1 && args[0]=="--sftp-task-registry"){SFTPTaskRegistryChecks.Run().GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--sftp-picked-files"){SFTPFileSelectionChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==1 && args[0]=="--sftp-browser-state"){SFTPBrowserStateChecks.Run();return;}
        if(args.Length==1 && args[0]=="--remote-directory"){RemoteDirectoryChecks.Run();return;}
        if(args.Length==3 && args[0]=="--ssh-native-pipeline"){SSHNativePipelineChecks.Run(args[1],args[2]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--ssh-external-inspect")
        {var r=Ion.Platform.SSHBridge.SSHExternalConfig.Resolve([args[1]]);Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new{managed=r.Target!=null,source=r.Target?.Source,hops=r.Route.Length,authentication=r.Route.Select(h=>h.Authentication),reason=r.NativeReason}));return;}
        if(args.Length==2 && args[0]=="--ssh-external-config"){SSHExternalConfigChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--ssh-bridge-commands"){SSHBridgeCommandChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==4 && args[0]=="--ssh-bridge"){SSHBridgeChecks.Run(int.Parse(args[1]),args[2],args[3]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--u3-queue"){SFTPQueueChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--workbench-checks"){WorkbenchChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--workbench-fixture"){WorkbenchChecks.Run(args[1],true).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w6-diagnostics") {W6Checks.DiagnosticsAndLogs(args[1]);return;}
        if(args.Length==4 && args[0]=="--w6-stress") {W6Checks.Soak(args[1],int.Parse(args[2]),args[3],true);return;}
        if(args.Length==4 && args[0]=="--w6-soak") {W6Checks.Soak(args[1],int.Parse(args[2]),args[3]);return;}
        if(args.Length==3 && args[0]=="--w5-workflow") {SyncChecks.Workflow(int.Parse(args[1]),args[2]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w5-reset") {SyncChecks.Reset(int.Parse(args[1])).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w5-network") {SyncChecks.Network(int.Parse(args[1])).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w5-models") {SyncChecks.Models(args[1]);return;}
        if(args.Length==2 && args[0]=="--w4-final") {SFTPFinalChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==3 && args[0]=="--w4-resume-child") {SFTPBatchChecks.ResumeChild(args[1],args[2]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w4-recovery") {SFTPBatchChecks.RecoveryOnly(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w4-batch") {SFTPBatchChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w4-storage") {SFTPTransferChecks.StorageFailure(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w4-transfer") {SFTPTransferChecks.Run(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==2 && args[0]=="--w4-gui-setup") {SFTPChecks.PrepareGUI(args[1]).GetAwaiter().GetResult();return;}
        if(args.Length==1 && args[0]=="--w4-sftp") {SFTPChecks.Run().GetAwaiter().GetResult();return;}
        if (args.Length == 2 && args[0] == "--w3-agent") { SSHSessionChecks.Agent(args[1]).GetAwaiter().GetResult(); return; }
        if (args.Length == 1 && args[0] == "--w3-lifecycle") { SSHSessionChecks.Lifecycle().GetAwaiter().GetResult(); return; }
        if (args.Length == 2 && args[0] == "--w3-gui-setup") { SSHSessionChecks.PrepareGUI(args[1]).GetAwaiter().GetResult(); return; }
        if (args.Length == 3 && args[0] == "--w3-ssh") { SSHSessionChecks.Run(args[1], args[2]).GetAwaiter().GetResult(); return; }
        if (args.Length == 2 && args[0] == "--w3-models") { SSHModelChecks.Run(args[1]).GetAwaiter().GetResult(); return; }
        if (args.Length == 2 && args[0] == "--vault-lock-probe" && OperatingSystem.IsWindows())
        {
            try { using var duplicate = new Ion.Platform.SSHVaultFile(args[1]); Environment.ExitCode = 3; }
            catch (IOException) { Console.WriteLine("PASS child process refused concurrent vault ownership"); }
            return;
        }
        if (args.Length == 3 && args[0] == "--vault-only") { VaultChecks.Run(args[1], args[2]); return; }
        if (args.Length != 1) throw new ArgumentException("Absolute DLL path required");
        SettingsChecks.Run();
        IntPtr library = NativeLibrary.Load(Path.GetFullPath(args[0]));
        NativeLibrary.SetDllImportResolver(typeof(Terminal).Assembly, (name, _, _) => name == "ion-windows-core.dll" ? library : IntPtr.Zero);
        ThemeChecks.Run();
        TitleChecks.Run();
        try
        {
            using (var t = new Terminal(20, 4))
            {
                t.Feed("\u001b[38;2;17;34;51mA\u001b[0m中😀e\u0301"); Frame f = t.ReadFrame();
                Check(f.Cells[0].Text == "A" && f.Cells[0].Fg == 0x112233, "true color survives ABI");
                Check(f.Cells[1].Text == "中" && f.Cells[1].Width == 2 && f.Cells[2].Text == "😀" && f.Cells[2].X == 3, "CJK/Emoji widths and spacer omission");
                Check(f.Cells[3].Text == "e\u0301", "combining grapheme copied without truncation");
                Check(f.Cells[4].Fg == 0xd8dee9 && f.Background == 0x101420, "configured default foreground remains visible");
                t.Colors(0x202530, 0xf5f6f8); var themed = t.ReadFrame();
                Check(themed.Background == 0xf5f6f8 && themed.Cells[0].Fg == 0x112233 && themed.Cells[4].Fg == 0x202530 && themed.Cells[1].Text == "中", "live theme preserves explicit colors, text and widths");
                ulong revision = t.Revision(); t.Resize(10, 6); Check(t.Revision() != revision, "resize advances frame version");
                for (int i = 0; i < 30; i++) t.Feed($"\r\nLINE{i:D2}");
                string active = Line(t.ReadFrame(), 0); t.Scroll(-10); Check(Line(t.ReadFrame(), 0) != active, "viewport scrolls through actual scrollback");
                t.Feed("\u001b[?1049h\u001b[HALT"); Check(Line(t.ReadFrame(), 0).Contains("ALT"), "alternate screen"); t.Feed("\u001b[?1049l");
            }
            using (var left = new Terminal()) using (var right = new Terminal())
            {
                left.Feed("LEFT"); right.Feed("RIGHT"); Check(Line(left.ReadFrame(), 0) == "LEFT" && Line(right.ReadFrame(), 0) == "RIGHT", "independent surfaces");
            }
            for (int i = 0; i < 100; i++) { using var t = new Terminal(80, 24); t.Feed("\u001b[32m生命周期中😀\u001b[0m"); _ = t.ReadFrame(); }
            Console.WriteLine("PASS 100 managed frame/create/dispose cycles");
            using (var throughput = new Terminal(100, 30))
            {
                string payload = string.Concat(Enumerable.Repeat("\u001b[32mVT 基线 😀 0123456789\u001b[0m\r\n", 512));
                int per = System.Text.Encoding.UTF8.GetByteCount(payload); var watch = Stopwatch.StartNew();
                for (int i = 0; i < 128; i++) throughput.Feed(payload);
                double seconds = watch.Elapsed.TotalSeconds; watch.Restart(); for (int i = 0; i < 30; i++) _ = throughput.ReadFrame();
                Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new { parserBytes = per * 128, parserSeconds = seconds, parserMiBPerSecond = per * 128 / seconds / 1048576, frameCopyAverageMs = watch.Elapsed.TotalMilliseconds / 30, scope = "offline real VT parser and ABI frame copy, no GPU" }));
            }
            using (var t = new Terminal())
            {
                string cmd = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe"); var launchWatch = Stopwatch.StartNew(); t.Start(cmd, ["/D", "/Q"], Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)); double launchMs = launchWatch.Elapsed.TotalMilliseconds;
                t.Input(new { kind = "key", text = "cd" }); t.Input(new { key = "enter" });
                var cwdWatch = Stopwatch.StartNew(); bool cwdFound = false;
                while (cwdWatch.ElapsedMilliseconds < 2000) { var f = t.ReadFrame(); if (Enumerable.Range(0, f.Rows).Any(y => Line(f, y) == Environment.GetFolderPath(Environment.SpecialFolder.UserProfile))) { cwdFound = true; break; } Thread.Sleep(10); }
                Check(cwdFound, "configured starting directory reaches real shell");
                t.Input(new { kind = "key", text = "echo ENCODED_INPUT" }); t.Input(new { key = "enter" });
                var deadline = Stopwatch.StartNew(); bool observed = false; while (deadline.ElapsedMilliseconds < 10000) { var f = t.ReadFrame(); if (f.Cells.Any(c => c.Text == "E")) { observed = true; break; } Thread.Sleep(30); }
                Check(observed, "shared input encoder reaches ConPTY");
                var echoes = new List<double>();
                for (int i = 0; i < 10; i++)
                {
                    string marker = $"ION_ECHO_{i:D2}"; var echoWatch = Stopwatch.StartNew();
                    t.Input(new { kind = "key", text = "echo " + marker }); t.Input(new { key = "enter" }); bool found = false;
                    while (echoWatch.ElapsedMilliseconds < 2000) { Frame f = t.ReadFrame(); if (Enumerable.Range(0, f.Rows).Any(y => Line(f, y) == marker)) { found = true; break; } Thread.Sleep(5); }
                    Check(found, "command output appears within 2 seconds"); echoes.Add(echoWatch.Elapsed.TotalMilliseconds);
                }
                echoes.Sort(); Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new { launchHandshakeMs = launchMs, inputEchoSamples = 10, inputEchoMedianMs = echoes[5], inputEchoP95Ms = echoes[9], scope = "write to exact command output line in terminal state, no GPU latency" }));
                t.Resize(113, 37);
                t.Input(new { kind = "key", text = $"\"{Environment.ProcessPath}\" --conpty-size" });
                t.Input(new { key = "enter" });
                deadline.Restart();
                bool childSize = false;
                while (deadline.ElapsedMilliseconds < 10000)
                {
                    var frame = t.ReadFrame();
                    if (frame.Cols == 113 && frame.Rows == 37 &&
                        Enumerable.Range(0, frame.Rows).Any(y => Line(frame, y) == "ION_PTY_SIZE_113x37"))
                    {
                        childSize = true;
                        break;
                    }
                    Thread.Sleep(20);
                }
                Check(childSize, "resized frame and real ConPTY child both report 113x37");
                t.Input(new { kind = "key", text = "exit 29" }); t.Input(new { key = "enter" });
                deadline.Restart(); while (t.Poll().Running == 1 && deadline.ElapsedMilliseconds < 10000) Thread.Sleep(20);
                Check(t.Poll().Running == 0 && t.Poll().ExitCode == 29, "encoded Enter and real child exit");
            }
            Console.WriteLine("PASS " + RuntimeInformation.ProcessArchitecture);
        }
        finally { NativeLibrary.Free(library); }
    }
}
