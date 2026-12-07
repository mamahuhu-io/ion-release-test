using System.Runtime.Versioning;
using System.Text.Json;
namespace Ion.Platform;

public sealed record SFTPRecoveryCandidate(string RecordPath,bool? Upload,string LocalPath,string RemotePath,string Phase,bool Eligible,string Reason,DateTime LastWrite)
{
    public override string ToString()=>SFTPEntry.DisplayText(string.IsNullOrEmpty(LocalPath)?Path.GetFileName(RecordPath):Path.GetFileName(LocalPath))+" · "+(Phase switch{"Completed"=>UILanguage.L("已完成","Completed"),"Cancelled"=>UILanguage.L("已取消","Cancelled"),"Failed"=>UILanguage.L("失败","Failed"),"OutcomeUnknown"=>UILanguage.L("结果待核验","Outcome unknown"),"Invalid"=>UILanguage.L("无效记录","Invalid record"),_=>UILanguage.L("未完成","Unfinished")})+(Eligible?UILanguage.L(" · 待校验"," · Validation required"):UILanguage.L(" · 不可直接恢复"," · Cannot resume directly"));
}
[SupportedOSPlatform("windows")]
public sealed partial class SSHSession
{
    public async Task<SFTPRecoveryCandidate[]> FindRecoveriesAsync(string directory,CancellationToken token=default)
    {
        await Ready.WaitAsync(token).ConfigureAwait(false);string identity=TransferIdentity();
        // Discovery is bounded and read-only. Eligibility is only a hint; RecoverTransferAsync revalidates everything.
        return await Task.Run(()=>
        {
            using var heldDirectory=SFTPLocalFile.GuardDirectory(directory);
            var candidates=new List<SFTPRecoveryCandidate>();
            void Add(SFTPRecoveryCandidate candidate)
            {
                candidates.Add(candidate);
                if(candidates.Count>200)candidates.Remove(candidates.OrderBy(c=>c.Eligible?1:0).ThenBy(c=>c.LastWrite).First());
            }
            foreach(string path in Directory.EnumerateFiles(directory,"sftp-transfer-*.json").Take(2048))
            {
                token.ThrowIfCancellationRequested();
                try
                {
                    using var held=new SFTPLocalFile(path);held.OpenSource(true);if(held.File!.Length>1024*1024)throw new InvalidDataException("Record exceeds size limit.");
                    var record=JsonSerializer.Deserialize<SFTPRecoveryRecord>(held.File,new JsonSerializerOptions{PropertyNameCaseInsensitive=true})??throw new InvalidDataException("Invalid record.");
                    if(record.LocalPath==null||record.LocalPath.Length>32767||record.Progress?.Phase?.Length>64)throw new InvalidDataException("Oversized record field.");
                    _=SFTPLocalFile.Validate(record.LocalPath);ValidateRemoteTransferPath(record.RemotePath);
                    string phase=record.Progress?.Phase??"Invalid";
                    string reason=record.Version==3?phase=="Completed"?"Already completed":phase=="OutcomeUnknown"?"Inspect destination before retry":"Replacement requires new decision":record.Version!=2?"Unsupported record version":record.Identity!=identity?"Different verified endpoint":record.Progress==null||Path.GetFileName(path)!="sftp-transfer-"+record.Progress.Id.ToString("N")+".json"?"Invalid record identity":phase=="OutcomeUnknown"?"Inspect destination before retry":phase=="Completed"?"Already completed":phase is not ("Transferring" or "Verifying" or "CheckingPartial" or "HashingSource" or "Failed" or "Cancelled" or "Connecting")?"Not resumable":"";
                    Add(new(path,record.Upload,record.LocalPath,record.RemotePath,phase,reason.Length==0,reason,File.GetLastWriteTimeUtc(path)));
                }
                catch(Exception ex)when(ex is IOException or JsonException or InvalidDataException or ArgumentException or UnauthorizedAccessException)
                {Add(new(path,null,"","","Invalid",false,"Unreadable or unsafe record",DateTime.MinValue));}
            }
            return candidates.OrderByDescending(c=>c.Eligible).ThenByDescending(c=>c.LastWrite).Take(200).ToArray();
        },token).ConfigureAwait(false);
    }
}
