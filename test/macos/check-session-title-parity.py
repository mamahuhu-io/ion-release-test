#!/usr/bin/env python3
"""Run the production Swift formatter against the same vectors as Ion.Tests."""
import pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix='ion-title-parity-') as temp:
    main = pathlib.Path(temp) / 'main.swift'
    main.write_text('''import Foundation
struct Case: Decodable { let Path: String?; let Job: String?; let Remote: String?; let Home: String?; let Expected: String }
let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
for c in cases {
    let actual = AutomaticTitleContext(path:c.Path, job:c.Job, remote:c.Remote, home:c.Home).title()
    precondition(actual == c.Expected, "Expected \\(c.Expected), got \\(actual)")
}
print("PASS \\(cases.count) shared Swift title vectors")
''')
    binary = pathlib.Path(temp) / 'check'
    subprocess.run(['swiftc', str(root/'macos/Sources/Features/Terminal/TitleFormatter.swift'), str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary), str(root/'windows/Ion.Tests/Fixtures/session-titles.json')], check=True)
