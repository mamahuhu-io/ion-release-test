using Ion.Platform;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SSHVaultWindow
{
    WebDAVProfile SyncCandidate()
    {
        var existing=sync?.Profile;var profile=new WebDAVProfile(existing?.Id??Guid.NewGuid(),syncEndpoint.Text,syncUser.Text,syncDirectory.Text,(string)syncNamespace.SelectedItem);if(existing!=null&&profile!=existing)profile=profile with{Id=Guid.NewGuid()};_=profile.Target();return profile;
    }
    async Task SyncRun(Func<CancellationToken,Task> work)
    {
        await Run(async token=>
        {
            syncError=null;try{await work(token);}
            catch(Exception ex){syncError=ex is SyncFailure?ex.Message:ex is System.Security.Cryptography.CryptographicException?L("保险库凭据不正确或完整性验证失败。","Incorrect vault credentials or integrity validation failed."):L("操作未完成，请检查当前状态后重试。","Operation incomplete; check current state and retry.");if(ex is SyncFailure{Code:"local_changed" or "remote_changed" or "target_changed"})InvalidateSyncReview();throw;}
            finally{syncProgressActive=false;}
        },"");
    }
    void InvalidateSyncReview()
    {
        if(flow=="sync-target"){syncTargetReview?.Dispose();syncTargetReview=null;syncServiceSecret.Password="";step=0;syncConfirmed.IsChecked=false;}
        else if(flow=="sync-join"){syncJoinReview?.Dispose();syncJoinReview=null;syncVaultSecret.Password="";step=0;syncConfirmed.IsChecked=false;}
        else ClearFlow();
    }
    IProgress<VaultSyncProgress> SyncProgress(CancellationToken token)
    {
        syncProgressActive=true;var owner=operation;return new Progress<VaultSyncProgress>(p=>{if(closed||!busy||!syncProgressActive||token.IsCancellationRequested||!ReferenceEquals(owner,operation))return;Report(p.Stage switch{"fetch"=>L("正在读取云端保险库…","Reading the cloud vault…"),"merge"=>L("正在比较并合并记录…","Comparing and merging records…"),"upload"=>L("正在条件写入加密数据…","Conditionally uploading encrypted data…"),"save"=>L("正在保存本机同步检查点…","Saving the local sync checkpoint…"),_=>L("正在完成同步…","Finishing sync…")});});
    }
    async Task ReviewSyncTarget()
    {
        var profile=SyncCandidate();string password=syncServiceSecret.Password;if(password.Length==0){Report(L("请输入 WebDAV 应用密码；重新探测时也需重新输入。","Enter the WebDAV app password, including when probing again."));return;}
        await SyncRun(async token=>{syncTargetReview?.Dispose();syncTargetReview=null;Report(L("正在探测目标及条件写保护…","Probing the destination and conditional-write protection…"));var review=await vault.ReviewSyncTargetAsync(profile,password,token);if(token.IsCancellationRequested||closed){review.Dispose();token.ThrowIfCancellationRequested();return;}syncTargetReview=review;syncServiceSecret.Password="";syncConfirmed.IsChecked=false;step=1;Report(L("目标已验证，尚未保存凭据或上传保险库。请审阅后确认。","Destination verified. Credentials are not saved and no vault uploaded. Review and confirm."));});
    }
    bool SyncConfirmation(){if(syncConfirmed.IsChecked==true)return true;Report(L("请先勾选已核对本次操作。","Check that you reviewed this operation."));return false;}
    async Task ApplySyncTarget()
    {
        if(syncTargetReview==null||!SyncConfirmation())return;var review=syncTargetReview;syncTargetReview=null;bool remote=review.RemoteExists;
        await SyncRun(async token=>{try{await vault.ApplySyncTargetAsync(review,true,token);token.ThrowIfCancellationRequested();ClearFlow();targetHasRemote=remote;flow="sync-ready";Report(L("目标已保存；尚未上传。请选择下一步。","Destination saved; nothing uploaded. Choose the next step."));}finally{review.Dispose();if(flow=="sync-target")step=0;}});
    }
    async Task ReviewSyncJoin()
    {
        string input=syncVaultSecret.Password;bool recovery=syncUseRecovery.IsChecked==true;if(input.Length==0){Report(L("请输入云库密码或恢复密钥。","Enter the cloud vault password or recovery key."));return;}
        await SyncRun(async token=>{syncJoinReview?.Dispose();syncJoinReview=null;syncVaultSecret.Password="";Report(L("正在验证云库并生成合并预览…","Validating the cloud vault and preparing the merge preview…"));var review=await vault.PreviewSyncJoinAsync(input,recovery,token);if(token.IsCancellationRequested||closed){review.Dispose();token.ThrowIfCancellationRequested();return;}syncJoinReview=review;syncConfirmed.IsChecked=false;step=1;Report(L("预览已就绪，本机库尚未改变。","Preview ready. The local vault is unchanged."));});
    }
    async Task ApplySyncJoin()
    {
        if(syncJoinReview==null||!SyncConfirmation())return;var review=syncJoinReview;syncJoinReview=null;int missing=review.MissingKeys;
        await SyncRun(async token=>{try{await vault.ConfirmSyncJoinAsync(review,token);token.ThrowIfCancellationRequested();ClearFlow();Report(global::Ion.Platform.UILanguage.F($"已加入云库并启用同步；{missing} 个私钥需要绑定。此设备现在使用云库密码和恢复密钥。请立即同步合并记录。",$"Joined the cloud vault and enabled sync; {missing} private keys need binding. This device now uses the cloud vault password and recovery key. Sync merged records now."));}finally{review.Dispose();if(flow=="sync-join")step=0;}});
    }
    void ReceiveSyncResult(VaultSyncResult result)
    {
        syncProgressActive=false;ClearFlow();syncConflictReview=result.Conflicts;if(result.Conflicts!=null){flow="sync-conflicts";SelectSection(2);}Report(result.Message);
    }
    async Task SyncNow()
    {
        if(busy||presenting)return;if(flow!=null&&flow!="sync-conflicts"&&!await ConfirmDiscard())return;
        await SyncRun(async token=>{var result=await vault.SynchronizeWithProgressAsync(SyncProgress(token),token);token.ThrowIfCancellationRequested();ReceiveSyncResult(result);});
    }
    async Task ConfirmSyncOperation()
    {
        if(!SyncConfirmation())return;string kind=flow!;var deleted=syncDeletedSelection;var deletedReview=syncDeletedReview;
        await SyncRun(async token=>
        {
            if(kind=="sync-disable"){await vault.DisableSyncAsync(token);ClearFlow();Report(L("同步已关闭；本机与云端数据均保留。","Sync turned off; local and cloud data retained."));}
            else if(kind=="sync-forget"){await vault.ForgetSyncLinkAsync(token);ClearFlow();Report(L("已解除本机关联；本机主机及云端库未删除。","Local link forgotten; local hosts and cloud vault were not deleted."));}
            else if(kind=="sync-deleted")
            {
                if(deleted==null)throw new InvalidOperationException(L("请选择删除项。","Select a deleted item."));if(deletedReview==null)throw new InvalidOperationException("Review the deleted record again.");await vault.RestoreDeletedSyncItemReviewedAsync(deletedReview,deleted.Id,token);ClearFlow();Report(L("已恢复到本机；立即同步以传播恢复。","Restored locally; sync now to propagate restoration."));
            }
            else{Report(L("正在核对并启用同步…","Checking and enabling sync…"));await vault.EnableSyncAsync(token);var result=await vault.SynchronizeWithProgressAsync(SyncProgress(token),token);token.ThrowIfCancellationRequested();ReceiveSyncResult(result);}
        });
    }
    async Task ValidateSyncHeader()
    {
        var review=syncConflictReview;if(review==null||!syncChoices.TryGetValue("$password",out bool local)){Report(L("请先选择保留本机还是云端设置。","Choose local or cloud settings first."));return;}string input=syncHeaderSecret.Password;bool recovery=syncHeaderRecovery.IsChecked==true;if(input.Length==0){Report(L("请输入所选一侧的保险库密码或恢复密钥。","Enter the selected vault password or recovery key."));return;}
        await SyncRun(async token=>{syncHeaderSecret.Password="";var proof=await vault.ValidateSyncPasswordChoiceAsync(review,local,input,recovery,token);token.ThrowIfCancellationRequested();syncPasswordReview=proof;Report(L("所选密码／恢复设置已验证，请核对其他冲突后应用。","Selected password/recovery settings validated. Review other conflicts, then apply."));});
    }
    async Task ResolveSync()
    {
        var review=syncConflictReview;if(review==null||review.Items.Any(id=>!syncChoices.ContainsKey(id))){Report(L("每一项都需要明确选择。","Choose a side explicitly for every item."));return;}var choices=syncChoices.ToDictionary(p=>p.Key,p=>p.Value,StringComparer.Ordinal);var proof=syncPasswordReview;
        await SyncRun(async token=>{var result=await vault.ResolveSyncConflictsAsync(review,choices,proof,SyncProgress(token),token);token.ThrowIfCancellationRequested();ReceiveSyncResult(result);});
    }
}
