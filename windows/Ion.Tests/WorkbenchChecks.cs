using Ion.Platform;
using System.Text.Json;
static class WorkbenchChecks
{
    internal static async Task Run(string path,bool fixture=false)
    {
        if(Directory.Exists(path))throw new IOException("Use a fresh directory");
        using var vault=new SSHVaultService(new AppPaths(path));
        await vault.CreateAsync("PUBLIC-workbench-password");
        await vault.EditAsync(d=>d.Upsert(new(){Connection=new(){Alias="public-sftp",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"},"Local SFTP fixture"));
        var rows=await vault.ConnectionSummariesAsync();
        string json=JsonSerializer.Serialize(rows);
        if(rows.Length!=1 || rows[0].Alias!="public-sftp" || json.Contains("PUBLIC-SFTP-FIXTURE") || json.Contains("KeyPassphrase"))throw new Exception("Connection display projection leaked credentials");
        if(fixture)
        {
            using var trust=new SSHTrustStore(new AppPaths(path));var host=(await vault.SnapshotAsync()).Hosts[0];
            using var session=new SSHSession([host],(key,ct)=>trust.VerifyAsync(key,(_,_)=>Task.FromResult(true),ct),(_,_)=>Task.FromResult<string[]?>(null));
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));session.Dispose();await session.Completion;
            Console.WriteLine("PASS seeded public UI fixture and loopback trust");return;
        }
        vault.AutoLockInterval=TimeSpan.FromSeconds(2);var deadline=System.Diagnostics.Stopwatch.StartNew();
        while(vault.IsUnlocked && deadline.Elapsed.TotalSeconds<15)
        {
            try{_ = await vault.ConnectionSummariesAsync();}catch(OperationCanceledException){}catch(InvalidOperationException) when(!vault.IsUnlocked){}
            await Task.Delay(150);
        }
        if(vault.IsUnlocked)throw new Exception("Passive sidebar refresh prevented idle lock");
        Console.WriteLine("PASS secret-free connection summaries and idle lock during passive refresh");
    }
}
