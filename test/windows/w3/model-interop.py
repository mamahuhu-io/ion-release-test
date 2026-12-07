#!/usr/bin/env python3
"""Validate Windows public payloads with current Swift model declarations."""
import pathlib, subprocess, sys
root = pathlib.Path(__file__).resolve().parents[3]
out = root / 'windows/artifacts/w3-vault'
shared = (root / 'macos/Sources/Features/SSH/SSHSharedModels.swift').read_text()
vault = (root / 'macos/Sources/Features/SSH/SSHVault.swift').read_text()
host = vault[vault.index('struct SSHVaultHost:'):vault.index('struct SSHVaultPayload:')]
code = 'import Foundation\nenum L10n { static func tr(_ s: String) -> String { s } }\n' + shared + host + r'''
for path in CommandLine.arguments.dropFirst() {
    let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath:path))) as! [String:Any]
    let catalog = try JSONDecoder().decode(SSHHostCatalogDocument.self, from: JSONSerialization.data(withJSONObject:payload["catalog"]!))
    try SSHCatalogValidation.validate(catalog)
    let hosts = try JSONDecoder().decode([SSHVaultHost].self, from: JSONSerialization.data(withJSONObject:payload["hosts"]!))
    for host in hosts { try SSHConnectionValidation.validate(host.connection) }
    print("PASS actual Swift catalog and host decoders/validators: \(hosts.count) hosts / \(catalog.groups.count) groups")
}
'''
(out/'model-interop.swift').write_text(code)
subprocess.run(['swiftc',str(out/'model-interop.swift'),'-o',str(out/'model-interop')],check=True)
subprocess.run([str(out/'model-interop'),*sys.argv[1:]],check=True)
