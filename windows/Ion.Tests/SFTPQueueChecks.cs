using Ion.Platform;
using System.Security.Cryptography;

static class SFTPQueueChecks
{
    static SSHSession Connect(string user="fixture")=>new([new SSHHost{Connection=new(){Alias=user,Hostname="127.0.0.1",Port=22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
    static void Check(bool value,string label){if(!value)throw new Exception(label);Console.WriteLine("PASS "+label);}
    public static async Task Run(string data)
    {
        var legacy=System.Text.Json.JsonSerializer.Deserialize<AppSettings>("{}")!;legacy.Validate(false);
        Check(legacy.SftpPanelWidth==380,"legacy settings load with default file width");
        bool badWidth=false;try{(legacy with{SftpPanelWidth=double.NaN}).Validate(false);}catch(InvalidDataException){badWidth=true;}
        Check(badWidth,"nonfinite file width rejected before layout");
        if(Directory.Exists(data))throw new IOException("Use fresh test data");Directory.CreateDirectory(data);
        using var session=Connect("slow-transfer");await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
        await using var queue=new SFTPTransferQueue(session,data);
        string source=Path.Combine(data,"source.bin"),download=Path.Combine(data,"download.bin"),remote="/uploads/u3-"+Guid.NewGuid().ToString("N");
        File.WriteAllBytes(source,RandomNumberGenerator.GetBytes(1024*1024));
        await queue.EnqueueAsync(true,source,remote,"upload");var upload=queue.Snapshot.Single().Transfer;
        Check((await upload.Result.WaitAsync(TimeSpan.FromMinutes(2))).Phase=="Completed","session queue completes without any view");
        await queue.EnqueueAsync(false,download,remote,"download");await queue.Snapshot.Last().Transfer.Result.WaitAsync(TimeSpan.FromMinutes(2));
        Check(SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(download))),"queue upload/download content roundtrip");
        using var other=Connect();await other.Ready;await using var independent=new SFTPTransferQueue(other,data);
        await queue.EnqueueAsync(true,source,remote+"-cancel","cancel");var cancelled=queue.Snapshot.Last().Transfer;
        await queue.DisposeAsync();try{await cancelled.Result;}catch{ }
        Check(cancelled.Result.IsCompleted && !queue.Busy,"shutdown cancels and drains accepted transfers");
        bool rejected=false;try{await queue.EnqueueAsync(true,source,remote+"-closed","closed");}catch(ObjectDisposedException){rejected=true;}
        Check(rejected,"stopped queue refuses new work");
        await independent.EnqueueAsync(false,Path.Combine(data,"independent.txt"),"/readme.txt","independent");await independent.Snapshot.Single().Transfer.Result;
        Check(session.Running && other.Running,"queue shutdown preserves SSH and other session queue");
    }
}
