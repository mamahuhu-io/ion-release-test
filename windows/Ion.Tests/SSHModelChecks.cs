using System.Text;
using System.Text.Json.Nodes;
using Ion.Platform;

static class SSHModelChecks
{
    static void Check(bool ok, string name) { if (!ok) throw new Exception(name); Console.WriteLine("PASS W3b " + name); }
    static async Task Reject<T>(Func<Task> action, string name) where T : Exception { try { await action(); } catch (T) { Check(true, "reject " + name); return; } throw new Exception("Accepted " + name); }
    public static async Task Run(string data)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        string path = Path.GetFullPath(data); if (Directory.Exists(path)) throw new IOException("Use a new test directory.");
        Directory.CreateDirectory(path);
        try
        {
            using var vault = new SSHVaultService(new AppPaths(path));
            string recovery = await vault.CreateAsync("fixture-vault-password");
            await vault.EditAsync(d => { d.AddGroup("开发"); d.Upsert(new() { Connection = new() { Alias = "jump", Hostname = "127.0.0.1", User = "fixture" } }); d.Upsert(new() { Connection = new() { Alias = "target", Hostname = "example.invalid", User = "fixture", ProxyJump = "jump" }, Authentication = "password", Password = "PUBLIC-FIXTURE-SECRET" }, "测试", "开发", "dev,DEV,中文", true); });
            var document = await vault.SnapshotAsync(); document.ValidateRouting();
            Check(document.Hosts.Length == 2 && document.Groups.Single() == "开发", "hosts groups and routing");
            Check(!File.ReadAllText(Path.Combine(path, "ssh-vault/vault.json")).Contains("PUBLIC-FIXTURE-SECRET"), "credentials absent from ciphertext JSON");
            var node = JsonNode.Parse(document.Encode())!; node["catalog"]!["hosts"]![0]!["lastConnected"] = 0.0; node["futureOptional"] = new JsonObject { ["preserve"] = "未知字段" };
            var decoded = SSHDocument.Parse(Encoding.UTF8.GetBytes(node.ToJsonString()));
            Check(JsonNode.Parse(decoded.Encode())!["futureOptional"]!["preserve"]!.GetValue<string>() == "未知字段" && decoded.Catalog["hosts"]![0]!["lastConnected"]!.GetValue<double>() == 0, "unknown payload fields and 2001 epoch date preserved");
            var grouped=document.Clone(); var parent=grouped.GroupChoices.Single(); grouped.AddGroup("子组",parent.Id.ToString()); var child=grouped.GroupChoices.Single(g=>g.ParentId!=null);
            Check(child.PathName=="开发 / 子组","nested group identity and display");
            await Reject<InvalidDataException>(()=>{ grouped.Clone().UpdateGroup(parent.Id,"开发",child.Id); return Task.CompletedTask; },"group parent cycle");
            await Reject<InvalidDataException>(()=>{ grouped.Clone().RemoveGroup(parent.Id); return Task.CompletedTask; },"delete assigned or parent group");
            grouped.UpdateGroup(child.Id,"新子组",null); grouped.RemoveGroup(child.Id); grouped.Rename("jump","gateway");
            Check(grouped.Hosts.Single(h=>h.Connection.Alias=="target").Connection.ProxyJump=="gateway","rename updates jump references");
            byte[] backup = await vault.BackupAsync();
            using (var preview = await vault.PreviewRestoreAsync(backup, recovery, true))
            {
                byte[] changed = backup.ToArray(); changed[^1] ^= 1;
                await Reject<IOException>(() => vault.RestoreAsync(preview, changed), "backup changed after preview");
                await vault.EditAsync(d => d.AddGroup("stale-preview"));
                await Reject<IOException>(() => vault.RestoreAsync(preview, backup), "current vault changed after preview");
            }
            using (var preview = await vault.PreviewRestoreAsync(backup, "fixture-vault-password")) { await vault.RestoreAsync(preview, backup); Check((await vault.SnapshotAsync()).Groups.Length == 1, "restore applies validated preview"); }
            using(var lockedPreview=await vault.PreviewRestoreAsync(backup,"fixture-vault-password")) { Action broken=()=>throw new Exception("observer"); vault.LockRequested+=broken; await vault.LockAsync(); vault.LockRequested-=broken; Check(!vault.IsUnlocked,"throwing observer cannot prevent lock"); await vault.UnlockAsync("fixture-vault-password"); await Reject<OperationCanceledException>(()=>vault.RestoreAsync(lockedPreview,backup),"restore preview invalid after lock"); }
            var target = (await vault.SnapshotAsync()).Hosts.Single(h => h.Connection.Alias == "target");
            await vault.EditAsync(d => d.Upsert(target with { Connection = target.Connection with { Hostname = "changed.invalid" } }));
            Check((await vault.SnapshotAsync()).Hosts.Single(h => h.Connection.Alias == "target").Password == null, "endpoint edit clears previous credential");
            await vault.ChangePasswordAsync("fixture-new-password"); await vault.LockAsync();
            Check(!vault.IsUnlocked, "lock removes unlocked document");
            await Reject<InvalidOperationException>(() => vault.EditAsync(d => d.AddGroup("locked")), "edit locked vault");
            await Reject<System.Security.Cryptography.CryptographicException>(() => vault.UnlockAsync("fixture-vault-password"), "old password after change");
            await vault.UnlockAsync(recovery, true); Check(vault.IsUnlocked, "recovery after password change"); await vault.LockAsync();
            using (var cancel = new CancellationTokenSource()) { cancel.Cancel(); await Reject<OperationCanceledException>(() => vault.UnlockAsync("fixture-new-password", token: cancel.Token), "cancelled unlock"); }
            var pending = vault.UnlockAsync("fixture-new-password"); var locking = vault.LockAsync(); await Reject<OperationCanceledException>(() => pending, "lock invalidates pending unlock"); await locking;
            Check(!vault.IsUnlocked, "late unlock cannot reopen locked vault");
            await vault.UnlockAsync("fixture-new-password");
            var cycle = (await vault.SnapshotAsync()).Clone(); cycle.Upsert(new() { Connection = new() { Alias = "jump", Hostname = "127.0.0.1", ProxyJump = "target" } });
            await Reject<InvalidDataException>(() => { cycle.ValidateRouting(); return Task.CompletedTask; }, "jump cycle in shared Zig rules");
            var missing = new SSHDocument(); missing.Upsert(new() { Connection = new() { Alias = "a", Hostname = "a", ProxyJump = "missing" } });
            await Reject<InvalidDataException>(() => { missing.ValidateRouting(); return Task.CompletedTask; }, "missing jump dependency");
            var config = SSHConfigImport.Preview("Host good\n HostName localhost\n Port 22\nHost rejected\n ProxyCommand echo unsafe\nHost *\n User wildcard\nMatch all\n User no\nHost badport\n Port nope\n");
            Check(config.Hosts.Length == 1 && config.Hosts[0].Connection.Alias == "good" && config.Warnings.Length > 0, "restricted config import previews unsupported directives");
            var readonlyNode = JsonNode.Parse((await vault.SnapshotAsync()).Encode())!; readonlyNode["sync"] = new JsonObject { ["backend"] = "future" };
            var readonlyDoc = SSHDocument.Parse(Encoding.UTF8.GetBytes(readonlyNode.ToJsonString())); Check(readonlyDoc.ReadOnly, "cloud association preserves payload and blocks edits");
            await Reject<InvalidOperationException>(() => { readonlyDoc.AddGroup("no"); return Task.CompletedTask; }, "edit synced payload before W5");
            Check(Directory.GetFiles(Path.Combine(path, "ssh-vault"), "*.bak").Length >= 5, "unique original ciphertext backups retained");
            vault.AutoLockInterval=TimeSpan.FromMilliseconds(1); await Task.Delay(11000); Check(!vault.IsUnlocked,"idle timer locks vault"); vault.AutoLockInterval=TimeSpan.FromMinutes(10); await vault.UnlockAsync("fixture-new-password");
            // Export a public valid full payload for the Apple decoder harness.
            File.WriteAllBytes(Path.Combine(path, "public-model.json"), (await vault.SnapshotAsync()).Encode());
        }
        catch { Console.WriteLine("W3b test evidence retained in isolated directory"); throw; }
    }
}
