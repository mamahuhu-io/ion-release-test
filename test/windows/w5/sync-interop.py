#!/usr/bin/env python3
"""Public vectors using verbatim Apple crypto/projection/stage/merge declarations.
Not a full macOS app or real-service acceptance test. No user data read.
"""
import pathlib,subprocess,sys
root=pathlib.Path(__file__).resolve().parents[3]
out=root/'windows/artifacts/w5';out.mkdir(parents=True,exist_ok=True)
(out/'payload.json').write_bytes((root/'test/windows/w5/payload.json').read_bytes())
v=(root/'macos/Sources/Features/SSH/SSHVault.swift').read_text()
s=(root/'macos/Sources/Features/SSH/SSHVaultSync.swift').read_text()
shared=(root/'macos/Sources/Features/SSH/SSHSharedModels.swift').read_text()
code='''import Foundation
import CryptoKit
import CommonCrypto
import Security
enum L10n { static func tr(_ s:String)->String{s} }
enum SSHVaultError: Error {case invalidFormat,invalidPassword,invalidRecovery}
enum SSHSyncError: Error {case invalid}
'''+shared+v[v.index('struct SSHVaultHost:'):v.index('struct SSHVaultPayload:')]+v[v.index('struct SSHVaultEnvelope:'):v.index('struct SSHVaultBackupPreview')]+v[v.index('enum SSHVaultCrypto {'):v.index('protocol SSHVaultKeyStore')]+s[s.index('struct SSHSyncEntry:'):s.index('struct SSHSyncConflict:')]+'''
PLACEHOLDER-PAYLOAD
struct SSHSyncConflict {let id:String;let local:SSHSyncEntry?;let remote:SSHSyncEntry?}
struct SSHSyncMerge {var document:SSHSyncDocument;var conflicts:[SSHSyncConflict]}
'''.replace('PLACEHOLDER-PAYLOAD',v[v.index('struct SSHVaultPayload:'):v.index('struct SSHVaultEnvelope:')])+s[s.index('enum SSHSyncCodec {'):s.index('    @MainActor static func apply(')]+ '}\n'+r'''
let folder=URL(fileURLWithPath:CommandLine.arguments[1])
if CommandLine.arguments.count>3 {
 let p=try JSONDecoder().decode(SSHVaultPayload.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[3])))
 try SSHCatalogValidation.validate(p.catalog);if let state=p.sync {try state.base.validate();try state.pending?.validate()}
 print("PASS actual Swift decodes Windows local payload with sync state")
}
if CommandLine.arguments.count>2 {
 let data=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))
 let e=try SSHVaultCrypto.decode(data)
 let key=try SSHVaultCrypto.unlock(data,password:"PUBLIC-sync-password")
 let body=try SSHVaultCrypto.open(e.ciphertext,key:SymmetricKey(data:key),id:e.id,kind:"cloud-sync")
 let doc=try JSONDecoder().decode(SSHSyncDocument.self,from:body);try doc.validate()
 print("PASS actual Swift decrypts and validates Windows cloud-sync envelope (\(doc.entries.count) entries)")
} else {
 let payload=try Data(contentsOf:folder.appendingPathComponent("payload.json"))
 let p=try JSONDecoder().decode(SSHVaultPayload.self,from:payload)
 let projected=try SSHSyncCodec.project(p)
 let staged=SSHSyncCodec.stage(projected,state:SSHVaultSyncState(backend:"io.mamahuhu.ion.sync.webdav",account:"fixture"))
 try staged.validate()
 var state=SSHVaultSyncState(backend:"io.mamahuhu.ion.sync.webdav",account:"fixture");state.base=staged
 let deleted=SSHSyncCodec.stage([:],state:state)
 var edited=staged
 let id=staged.entries.keys.sorted().first!
 var h=try JSONDecoder().decode(SSHSyncHost.self,from:staged.entries[id]!.body!);h.displayName="PUBLIC changed"
 edited.entries[id]=SSHSyncEntry(body:try SSHSyncCodec.encode(h))
 struct MergeVector:Codable {var base:SSHSyncDocument;var local:SSHSyncDocument;var remote:SSHSyncDocument;var pending:SSHSyncDocument?;var choices:[String:Bool];var expected:SSHSyncDocument;var conflicts:[String]}
 var vectors:[MergeVector]=[]
 for (b,l,r,p,c) in [(staged,deleted,edited,nil,[:]),(staged,deleted,edited,nil,[id:true]),(staged,deleted,edited,nil,[id:false]),(SSHSyncDocument(),deleted,staged,staged,[:]),(staged,edited,staged,nil,[:])] as [(SSHSyncDocument,SSHSyncDocument,SSHSyncDocument,SSHSyncDocument?,[String:Bool])] {
  let result=SSHSyncCodec.merge(base:b,local:l,remote:r,pending:p,choices:c)
  vectors.append(MergeVector(base:b,local:l,remote:r,pending:p,choices:c,expected:result.document,conflicts:result.conflicts.map(\.id)))
 }
 try SSHSyncCodec.encode(vectors).write(to:folder.appendingPathComponent("swift-merges.json"))
 let plain=try SSHSyncCodec.encode(staged)
 try plain.write(to:folder.appendingPathComponent("swift-sync.json"))
 let (e,key,_)=try SSHVaultCrypto.create(payload,password:"PUBLIC-sync-password")
 let cloud=SSHVaultEnvelope(id:e.id,salt:e.salt,iterations:e.iterations,passwordWrap:e.passwordWrap,recoveryWrap:e.recoveryWrap,ciphertext:try SSHVaultCrypto.seal(plain,key:SymmetricKey(data:key),id:e.id,kind:"cloud-sync"))
 try JSONEncoder().encode(cloud).write(to:folder.appendingPathComponent("swift-cloud.json"))
 print("PASS actual Swift projects/stages and emits cloud-sync encrypted vector")
}
'''
(out/'sync-interop.swift').write_text(code)
subprocess.run(['swiftc',str(out/'sync-interop.swift'),'-o',str(out/'sync-interop')],check=True)
subprocess.run([str(out/'sync-interop'),str(out),*sys.argv[1:]],check=True)
