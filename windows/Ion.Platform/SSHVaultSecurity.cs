using System.Security.Cryptography;
namespace Ion.Platform;

// Opaque, secret-free binding to a particular generation and ciphertext.
public sealed class SSHVaultSecurityReview
{
    internal readonly long Epoch;
    internal readonly byte[] Digest;
    internal SSHVaultSecurityReview(long epoch,byte[] bytes){Epoch=epoch;Digest=SHA256.HashData(bytes);}
}
public sealed partial class SSHVaultService
{
    public Task<SSHVaultSecurityReview> ReviewSecurityAsync(CancellationToken token=default)=>Serial(epoch=>
    {if(!Exists)throw new FileNotFoundException("No vault found.");_ = file.ReadUnchanged();return new SSHVaultSecurityReview(epoch,ciphertext);},token);
    void CheckReview(SSHVaultSecurityReview review,long epoch)
    {if(review.Epoch!=epoch||!CryptographicOperations.FixedTimeEquals(review.Digest,SHA256.HashData(ciphertext)))throw new InvalidOperationException("Vault changed after review. Review this operation again.");}
    public Task ChangePasswordReviewedAsync(SSHVaultSecurityReview review,string password,CancellationToken token=default)=>Serial(epoch=>
    {
        CheckReview(review,epoch);Unlocked();if(document!.ReadOnly)throw new InvalidOperationException("The vault is read-only.");
        var changed=SSHVaultCrypto.ChangePassword(envelope!,key!,password);Current(epoch,token);var bytes=SSHVaultCrypto.Encode(changed);file.Write(bytes);envelope=changed;ciphertext=bytes;Touch();return true;
    },token);
    public Task RecoverPasswordAsync(SSHVaultSecurityReview review,string recovery,string password,CancellationToken token=default)=>Serial(epoch=>
    {
        CheckReview(review,epoch);var bytes=file.ReadUnchanged()??throw new FileNotFoundException();var original=SSHVaultCrypto.Decode(bytes);var recovered=SSHVaultCrypto.Recover(original,recovery);
        try
        {
            byte[] plain=SSHVaultCrypto.DecryptPayload(original,recovered);SSHDocument parsed;try{parsed=SSHDocument.Parse(plain);}finally{CryptographicOperations.ZeroMemory(plain);}
            if(parsed.ReadOnly)throw new InvalidOperationException("The vault is read-only.");var changed=SSHVaultCrypto.ChangePassword(original,recovered,password);var encoded=SSHVaultCrypto.Encode(changed);Current(epoch,token);file.Write(encoded);key?.Dispose();key=recovered;envelope=changed;document=parsed;ciphertext=encoded;Touch();return true;
        }
        catch{recovered.Dispose();throw;}
    },token);
    public Task<string> RenewRecoveryAsync(SSHVaultSecurityReview review,CancellationToken token=default)=>Serial(epoch=>
    {
        CheckReview(review,epoch);Unlocked();if(document!.ReadOnly)throw new InvalidOperationException("The vault is read-only.");var renewed=SSHVaultCrypto.RenewRecovery(envelope!,key!);var bytes=SSHVaultCrypto.Encode(renewed.Envelope);Current(epoch,token);file.Write(bytes);envelope=renewed.Envelope;ciphertext=bytes;Touch();return renewed.Recovery;
    },token);
    public Task<byte[]> BackupReviewedAsync(SSHVaultSecurityReview review,CancellationToken token=default)=>Serial(epoch=>
    {CheckReview(review,epoch);Unlocked();return file.ReadUnchanged()??throw new FileNotFoundException();},token);
}
