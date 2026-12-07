using Ion.Platform;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

static class SFTPTransferChecks
{
    static void Check(bool ok,string name) {if(!ok)throw new Exception(name);Console.WriteLine("PASS W4b "+name);}
    static SSHSession Connect(string user="fixture")=>new([new SSHHost {Connection=new() {Alias=user,Hostname="127.0.0.1",Port=22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(k,t)=>Task.FromResult(true),(c,t)=>Task.FromResult<string[]?>(null));
    static string Hash(string file) {using var stream=File.OpenRead(file);return Convert.ToHexString(SHA256.HashData(stream));}
    static async Task Fail(Task task,string name) {try {await task.WaitAsync(TimeSpan.FromMinutes(3));}catch(IOException) {Check(true,name);return;}throw new Exception("Expected failure "+name);}
    static async Task Progress(SFTPTransfer task,Func<SFTPTransferProgress,bool> predicate)
    {using var timeout=new CancellationTokenSource(TimeSpan.FromMinutes(3));while(!predicate(task.Progress)) {if(task.Result.IsCompleted)throw new Exception("Transfer ended before progress condition: "+task.Progress);await Task.Delay(5,timeout.Token);}}
    public static async Task StorageFailure(string directory)
    {
        if(Directory.Exists(directory))throw new IOException("Use new isolated storage failure directory.");
        Directory.CreateDirectory(directory);string source=Path.Combine(directory,"source.txt");File.WriteAllText(source,"PUBLIC STORAGE FAILURE FIXTURE");
        using(var session=Connect("no-space"))
        {
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));string target="/uploads/no-space-"+Guid.NewGuid().ToString("N");
            var transfer=await session.TransferFileAsync(true,source,target,directory);await Fail(transfer.Result,"server storage exhaustion status fails transfer");
            var listing=await session.ListDirectoryAsync("/uploads");
            Check(transfer.Progress.Phase=="Failed" && transfer.Progress.TemporaryPath!=null && File.Exists(transfer.Progress.JournalPath) && !listing.Entries.Any(e=>SFTPPath.Join("/uploads",e.Name)==target),"storage exhaustion preserves temporary journal without final target and connection stays usable");
            session.Dispose();await session.Completion;
        }
        Check(SSHSession.ActiveNativeSessions==0 && SSHSession.ActiveNativeSFTPHandles==0 && SSHSession.ActiveNativeSFTPSubsystems==0,"storage failure releases all native handles");
    }
    public static async Task Run(string directory)
    {
        await StorageFailure(directory+"-storage");
        if(Directory.Exists(directory))throw new IOException("Use new isolated transfer directory.");
        Directory.CreateDirectory(directory);
        string source=Path.Combine(directory,"source-中文😀.bin");
        using(var f=File.Create(source)) {byte[] b=new byte[65536];new Random(17).NextBytes(b);for(int i=0;i<1024;i++)f.Write(b);}
        string largeRemote="";
        string expected=Hash(source),caseId=Guid.NewGuid().ToString("N");
        string racePath="/uploads/race-"+caseId+".txt",noRenamePath="/uploads/no-rename-"+caseId+".txt",lostAckPath="/uploads/lost-ack-"+caseId+".txt";
        foreach(string path in new[]{@"C:\CON.txt",@"C:\file:ads",@"\\server\share\file",@"C:\trailing. ",@"C:\a\..\b"})
            try {SSHSession.ValidateLocalTransferPath(path);throw new Exception("Accepted invalid path");}catch(InvalidDataException){Check(true,"reject ambiguous/reserved/local device path");}
        using(var session=Connect())
        {
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            string remote="/uploads/"+Guid.NewGuid().ToString("N")+"-中文😀.bin";largeRemote=remote;
            long managedBefore=GC.GetTotalMemory(true);
            var upload=await session.TransferFileAsync(true,source,remote,directory);
            await Progress(upload,p=>p.Bytes>65536);
            session.Send(Encoding.UTF8.GetBytes("echo TRANSFER_INTERACTIVE\n"));
            var text=new StringBuilder();using(var timeout=new CancellationTokenSource(TimeSpan.FromSeconds(10)))
                while(!text.ToString().Contains("REPLY:echo TRANSFER_INTERACTIVE")) {while(session.TryRead(out var b))text.Append(Encoding.UTF8.GetString(b));await Task.Delay(5,timeout.Token);}
            Check(true,"terminal remains interactive during upload");
            var uploaded=await upload.Result.WaitAsync(TimeSpan.FromMinutes(3));
            Check(uploaded.Phase=="Completed" && uploaded.SHA256==expected && uploaded.Bytes==64L*1024*1024,"64 MiB upload with SHA256 read-back and no-overwrite commit");
            string destination=Path.Combine(directory,"download-中文😀.bin");
            var download=await session.TransferFileAsync(false,destination,remote,directory);var result=await download.Result.WaitAsync(TimeSpan.FromMinutes(3));
            Check(result.Phase=="Completed" && Hash(destination)==expected,"64 MiB Unicode download, remote second read and local disk verification");
            Check(GC.GetTotalMemory(true)-managedBefore<32*1024*1024,"transfer managed memory remains bounded independently of file size");
            Check(!Directory.GetFiles(directory,"*.part").Any(),"successful downloads leave no temporary part");
            var existing=await session.TransferFileAsync(false,destination,remote,directory);await Fail(existing.Result,"existing local target rejected");Check(Hash(destination)==expected,"existing local data preserved");
            var remoteExisting=await session.TransferFileAsync(true,source,remote,directory);await Fail(remoteExisting.Result,"existing remote target rejected");
            var empty=Path.Combine(directory,"empty");File.WriteAllBytes(empty,[]);
            var zero=await session.TransferFileAsync(true,empty,"/uploads/"+Guid.NewGuid().ToString("N"),directory);Check((await zero.Result).Bytes==0,"empty file upload");
            using(var locked=File.Open(source,FileMode.Open,FileAccess.Read,FileShare.None))
            {var blocked=await session.TransferFileAsync(true,source,"/uploads/"+Guid.NewGuid().ToString("N"),directory);await Fail(blocked.Result,"local sharing violation");}
            var denied=await session.TransferFileAsync(true,source,"/denied/file",directory);await Fail(denied.Result,"remote permission denied");
            var race=await session.TransferFileAsync(true,source,racePath,directory);await Fail(race.Result,"target appears during final commit");
            Check(race.Progress.TemporaryPath!=null && File.Exists(race.Progress.JournalPath),"remote verified temporary state and journal retained after conflict");
            using(var record=JsonDocument.Parse(File.ReadAllText(race.Progress.JournalPath!))) {Check(record.RootElement.GetProperty("identity").GetString()!.Length==64 && !File.ReadAllText(race.Progress.JournalPath!).Contains("PUBLIC-SFTP-FIXTURE"),"journal binds verified endpoint identity without credentials");}
            string winner=Path.Combine(directory,"winner.txt");var readWinner=await session.TransferFileAsync(false,winner,racePath,directory);await readWinner.Result;Check(File.ReadAllText(winner)=="CONCURRENT-WINNER","concurrent winner is never overwritten");
            var noRename=await session.TransferFileAsync(true,empty,noRenamePath,directory);await Fail(noRename.Result,"no unsafe overwrite fallback when rename unsupported");
            var longDirectory=Path.Combine(directory,new string('a',120),new string('b',120));Directory.CreateDirectory(longDirectory);
            string longTarget=Path.Combine(longDirectory,"long.txt");var longFile=await session.TransferFileAsync(false,longTarget,"/readme.txt",directory);await longFile.Result;Check(File.ReadAllText(longTarget)=="PUBLIC SFTP FIXTURE","long local drive path");
            session.Dispose();await session.Completion;
        }
        using(var slow=Connect("slow-transfer"))
        {
            await slow.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var cancel=await slow.TransferFileAsync(true,source,"/uploads/"+Guid.NewGuid().ToString("N"),directory);
            await Progress(cancel,p=>p.Phase=="Verifying");cancel.Cancel();
            try {await cancel.Result;throw new Exception("Cancellation ignored");}catch(OperationCanceledException){Check(true,"upload cancellation drains native state");}
            Check(cancel.Progress.Phase=="Cancelled" && cancel.Progress.TemporaryPath!=null && File.Exists(cancel.Progress.JournalPath),"cancelled upload retains identifiable remote temporary file");
            string interruptedTarget=Path.Combine(directory,"partial-download.bin");
            var activeDownload=await slow.TransferFileAsync(false,interruptedTarget,largeRemote,directory);
            await Progress(activeDownload,p=>p.Bytes>0);
            bool parentHeld=false;try {Directory.Move(directory,directory+"-moved");}catch(IOException){parentHeld=true;}
            Check(parentHeld,"local parent directory cannot be replaced while transfer holds handles");
            activeDownload.Cancel();
            try {await activeDownload.Result;throw new Exception("Cancellation ignored");}catch(OperationCanceledException){Check(true,"active download cancellation");}
            Check(!File.Exists(interruptedTarget) && File.Exists(activeDownload.Progress.TemporaryPath),"cancelled download preserves only its temporary file");
            string localRace=Path.Combine(directory,"local-race.txt");
            var race=await slow.TransferFileAsync(false,localRace,"/readme.txt",directory);
            await Progress(race,p=>p.Bytes>0);File.WriteAllText(localRace,"LOCAL-WINNER");
            await Fail(race.Result,"local target appears during transfer");Check(File.ReadAllText(localRace)=="LOCAL-WINNER","local concurrent winner preserved by handle commit");
            var download=await slow.TransferFileAsync(false,Path.Combine(directory,"cancelled-download.bin"),"/readme.txt",directory);download.Cancel();
            try {await download.Result;throw new Exception("Cancellation ignored");}catch(OperationCanceledException){Check(true,"queued cancellation");}
            Check(slow.Running && (await slow.ListDirectoryAsync("/")).Entries.Length>0,"same SSH connection usable after transfer cancellation");
            slow.Dispose();await slow.Completion;
        }
        using(var bad=Connect("corrupt"))
        {
            await bad.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var corrupt=await bad.TransferFileAsync(true,source,"/uploads/"+Guid.NewGuid().ToString("N"),directory);await Fail(corrupt.Result,"corrupt remote write rejected by SHA256 read-back");
            bad.Dispose();await bad.Completion;
        }
        using(var disconnected=Connect("slow-transfer"))
        {
            await disconnected.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var transfer=await disconnected.TransferFileAsync(true,source,"/uploads/"+Guid.NewGuid().ToString("N"),directory);await Progress(transfer,p=>p.Bytes>0);
            disconnected.Send(Encoding.UTF8.GetBytes("drop\n"));await Fail(transfer.Result,"network interruption retains state");await disconnected.Completion;
            Check(File.Exists(transfer.Progress.JournalPath),"interrupted transfer journal preserved");
        }
        using(var unknown=Connect())
        {
            await unknown.Ready.WaitAsync(TimeSpan.FromSeconds(30));string empty=Path.Combine(directory,"empty");
            var pending=await unknown.TransferFileAsync(true,empty,lostAckPath,directory);await Fail(pending.Result,"lost commit acknowledgement is not reported as success");await unknown.Completion;
            Check(pending.Progress.Phase=="OutcomeUnknown","unknown commit outcome distinguished from failure");
        }
        Check(SSHSession.ActiveNativeSessions==0 && SSHSession.ActiveNativeSFTPHandles==0 && SSHSession.ActiveNativeSFTPSubsystems==0,"all SSH/SFTP native handles released");
    }
}
