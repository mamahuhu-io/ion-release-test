# Ion Text Highlighter — text preview extension

The maintained optional SwiftHighlight engine, version 0.1.0, protocol v1.
This extension is built separately and is not bundled with Ion. This development package is opt-in and **Custom**, not an
Official Developer ID release. It does not update your Ion settings automatically.

From the Ion repository root, using Xcode's Swift 6.1+ toolchain and Python 3:

```sh
python3 extensions/text-highlighter/scripts/build.py
# If the configured proxy cannot reach GitHub, explicitly opt into direct download:
python3 extensions/text-highlighter/scripts/build.py --direct
```

The first run downloads a pinned official source archive, checks `upstream.lock.json`'s
SHA-256 and extracts an allowlist into ignored `.upstream/`. Later builds verify
and restore that source without network access. SwiftPM uses a local path to this
verified dependency; there is no floating branch or ambient Git mirror. No upstream
source files are modified for macOS. Windows builds add a C runtime import to two
files in the verified source cache. Ion's wrapper adds MIME-aware HTML rules at runtime.
The archive's Screenshots and CI are excluded from the build cache. Keep its MIT
notice. Neither the source cache nor build artifacts are committed.

`dist/IonTextHighlighter-0.1.0-macos-arm64-development/ion-text-highlighter` is the
standalone executable, with a ZIP, SHA-256 and build record beside its folder.
Output is not overwritten: use `--output /path/to/new-directory` for another build.
`--arch x86_64` supports cross-building, but Intel runtime is not validated here.
Target minimum is macOS 13; the actual acceptance machine runs macOS 27.0.1.
No resource folder, Swift compiler, Python, Node.js or runtime downloads are needed
by the installed executable. Only system frameworks/runtime libraries are linked.

In Ion General > Text preview highlighter, select the **executable**, confirm
Custom trust, test, then enable. Expect `Ion Text Highlighter 0.1.0 · 33 languages`.
When migrating from a retired engine, reselect this executable, trust/test and enable;
choose Automatic or a language from the new list. Existing trust is not migrated.

```sh
# Prepare the verified dependency before calling SwiftPM directly on a fresh checkout:
python3 extensions/text-highlighter/scripts/build.py --prepare-only
swift test --package-path extensions/text-highlighter --disable-sandbox -c release -Xswiftc -Osize
python3 extensions/text-highlighter/scripts/check.py /absolute/path/to/ion-text-highlighter
```

The wrapper uses UTF-8 token offsets and maps scopes to the host's eight foreground
roles. It preserves line state, validates ranges, merges equal adjacent roles and
caps spans. CLI accepts only info/request commands, bounded JSON stdin and one JSON
stdout. A one-shot deadline watchdog terminates only this helper and returns an
empty `budget_exceeded` response if even a single long line exceeds the budget.
Normal host cancellation still belongs to Ion's existing process client.

The engine is a syntax tokenizer, not a compiler or semantic analyzer. 33 grammars
include shared families: JavaScript includes JSX; SCSS also covers basic Less;
Shell groups several shells. Template extensions do not imply complete framework
syntax support. Markdown/Diff map to existing foreground roles, without introducing
new rich text or diff backgrounds. Unknown HTML MIME bodies remain plain; JSON/LD+JSON,
JavaScript/module and CSS have explicit handling. No preview source is executed.

On Windows, run the build from a Swift and Visual Studio developer environment
for the target architecture. Point `--runtime-dir` at the matching Swift
redistributable DLL directory.

```powershell
python extensions/text-highlighter/scripts/build.py --arch arm64 --runtime-dir C:\path\to\runtime\bin
python extensions/text-highlighter/scripts/check.py C:\path\to\ion-text-highlighter.exe
```

Use `--arch x86_64` with the x64 runtime and SDK for the x64 package.
Extract the package and keep its DLLs beside the executable. In Ion Settings →
General → File preview, choose `ion-text-highlighter.exe`, review its source and
fingerprint, then select **Trust and test**. Ion copies the executable and its
adjacent DLLs to its local data directory. Select **Enable** to add the language
selector to the SFTP preview and synchronization comparison.

Full scope, actual artifact sizes, performance, installation and limits:
local evaluation.
