import AppKit
import Foundation
import Testing
@testable import Ghostty

struct TitleFormatterTests {
    @Test func replacesSessionMetadata() {
        let metadata = TitleMetadata(
            user: "alice",
            host: "workstation",
            tty: "/dev/ttys001",
            job: "vim",
            profileName: "Work")

        #expect(
            TitleFormatter.format(
                "{user}@{host}:{tty} {job} [{profile-name}]",
                terminalTitle: "shell",
                metadata: metadata) == "alice@workstation:/dev/ttys001 vim [Work]")
    }

    @Test func fallsBackWhenMetadataIsEmpty() {
        let metadata = TitleMetadata(user: "alice")

        #expect(
            TitleFormatter.format(
                "{host|localhost} — {profile-name|Ion}",
                terminalTitle: "shell",
                metadata: metadata) == "localhost — Ion")

        #expect(
            TitleFormatter.format("{job}", terminalTitle: "shell", metadata: metadata) == "")
    }

    @Test func formatsDirectoryNameFromWorkingDirectory() {
        let metadata = TitleMetadata(pwd: "/Users/alice/Projects/Ion/")
        #expect(
            TitleFormatter.format("Ion — {directory}", terminalTitle: "shell", metadata: metadata)
                == "Ion — Ion")
    }

    @Test func formatsExecutableNameFromJob() {
        let metadata = TitleMetadata(job: "/opt/homebrew/bin/codex --full-auto")
        #expect(
            TitleFormatter.format("Ion ({job-name|directory|Ion})", terminalTitle: "shell", metadata: metadata)
                == "Ion (codex)")
    }

    @Test func preservesUnknownFields() {
        #expect(
            TitleFormatter.format(
                "{unknown} {title}",
                terminalTitle: "shell") == "{unknown} shell")
    }

    @Test func manualOverrideWins() {
        #expect(TitleFormatter.preferredTitle(override: "Manual", formatted: "Computed") == "Manual")
        #expect(TitleFormatter.preferredTitle(override: nil, formatted: "Computed") == "Computed")
    }

    @Test func automaticLocationAndProgram() {
        #expect(AutomaticTitleContext(path: "/work/Ion", job: "codex --full-auto").title() == "Ion · codex")
        #expect(AutomaticTitleContext(path: "/work/ink-new", job: "/usr/bin/vim file").title() == "ink-new · vim")
        #expect(AutomaticTitleContext(path: "/work/Ion").title() == "Ion")
        #expect(AutomaticTitleContext(job: "codex").title() == "codex")
        #expect(AutomaticTitleContext().title() == "Ion")
        #expect(AutomaticTitleContext(path: "/").title() == "/")
        #expect(AutomaticTitleContext(path: "/Users/alice", home: "/Users/alice").title() == "~")
        #expect(AutomaticTitleContext(path: "/work/中文 空格%目录/").title() == "中文 空格%目录")
    }

    @Test func remoteIdentityNeverNeedsLocalDirectory() {
        #expect(AutomaticTitleContext(job: "ssh", remote: "prod-api").title() == "prod-api · ssh")
        let remote = AutomaticTitleContext(path: "/srv/backend", job: "codex", remote: "prod-api",
                                           user: "alice", port: 2222, home: nil)
        #expect(remote.title() == "prod-api: backend · codex")
        #expect(remote.title(includeUser: true, includePort: true) == "alice@prod-api:2222: backend · codex")
        #expect(AutomaticTitleContext(path: "/Users/alice", remote: "prod", home: "/Users/alice").title() == "prod: alice")
    }

    @Test func remoteRootDirectoryKeepsOnePathSlash() {
        for report in ["file://A3/", "kitty-shell-cwd://A3/"] {
            let directory = TitleDirectoryReport(report)
            #expect(directory?.path == "/")
            let context = AutomaticTitleContext(path: directory?.path, remote: directory?.host, home: nil)
            #expect(context.title() == "A3: /")
            #expect(context.title(pathDepth: 3) == "A3: /")
        }
        #expect(AutomaticTitleContext(path: "/", job: "codex", remote: "A3").title() == "A3: / · codex")
        #expect(AutomaticTitleContext(path: "/", job: "vim").title() == "/ · vim")
        #expect(AutomaticTitleContext(job: "ssh", remote: "A3").title() == "A3 · ssh")
    }

    @Test func remoteDirectorySeparatorHandlesPathsAndConnectionDetails() {
        #expect(AutomaticTitleContext(path: "/srv/backend/", remote: "A3").title() == "A3: backend")
        #expect(AutomaticTitleContext(path: "/srv/中文 空格%目录", remote: "A3").title() == "A3: 中文 空格%目录")
        let root = AutomaticTitleContext(path: "/", remote: "A3", user: "alice", port: 2222, home: nil)
        #expect(root.title(includeUser: true, includePort: true) == "alice@A3:2222: /")
        #expect(root.details == "A3\nalice\n2222\n/")
    }

    @Test func remoteParentDisambiguationPreservesPathSlashes() {
        let first = UUID(), second = UUID()
        let labels = TitleDisambiguator.labels([
            .init(id: first, context: .init(path: "/srv/backend", remote: "A3")),
            .init(id: second, context: .init(path: "/opt/backend", remote: "A3"))
        ])
        #expect(labels[first] == "A3: srv/backend")
        #expect(labels[second] == "A3: opt/backend")
    }

    @Test func parsesSSHWithoutExecutingShellSyntax() {
        #expect(TitleSSHIdentity.isSSHCommand("ssh $TARGET"))
        #expect(TitleSSHIdentity.isSSHCommand("command /usr/bin/ssh -Z unknown"))
        #expect(!TitleSSHIdentity.isSSHCommand("echo ssh prod"))
        #expect(TitleSSHIdentity.parse("ssh prod") == .init(host: "prod"))
        #expect(TitleSSHIdentity.parse("ssh -o User=alice -o 'Port 2222' prod") ==
                .init(host: "prod", user: "alice", port: 2222))
        #expect(TitleFormatter.jobName(from: "'/path with space/codex' --flag") == "codex")
        #expect(TitleSSHIdentity.parse("command /usr/bin/ssh -v -J jump -p2222 -l alice -- prod") ==
                .init(host: "prod", user: "alice", port: 2222))
        #expect(TitleSSHIdentity.parse("ssh -o 'ProxyCommand=nc %h %p' root@prod") == .init(host: "prod", user: "root"))
        #expect(TitleSSHIdentity.parse("ssh ssh://alice@prod:2222") == .init(host: "prod", user: "alice", port: 2222))
        for command in ["ssh", "ssh -p", "ssh -p99999 prod", "ssh -G prod", "ssh -Q cipher", "echo ssh prod",
                        "ssh $TARGET", "ssh prod && echo done", "ssh 'unterminated", "ssh -Z prod"] {
            #expect(TitleSSHIdentity.parse(command) == nil, "Unexpected target for \(command)")
        }
    }

    @Test func remoteDirectoryEncodingAndValidation() {
        #expect(TitleDirectoryReport("kitty-shell-cwd://prod/srv/中文 %20 #?")?.path == "/srv/中文 %20 #?")
        #expect(TitleDirectoryReport("file://prod/srv/a%20b%2520")?.path == "/srv/a b%20")
        for report in ["https://prod/a", "file://user:password@prod/a", "file://prod/a?query", "file://prod/a%0Ab", "file:///a"] {
            #expect(TitleDirectoryReport(report) == nil)
        }
    }

    @Test func disambiguatesMinimumParentThenAccountsAndPorts() {
        let first = UUID(), second = UUID(), third = UUID()
        let labels = TitleDisambiguator.labels([
            .init(id: first, context: .init(path: "/work/api", job: "codex")),
            .init(id: second, context: .init(path: "/demo/api", job: "codex")),
            .init(id: third, context: .init(path: "/else/unique", job: "codex"))
        ])
        #expect(labels[first] == "work/api · codex")
        #expect(labels[second] == "demo/api · codex")
        #expect(labels[third] == "unique · codex")
        let remote = TitleDisambiguator.labels([
            .init(id: first, context: .init(remote: "prod", user: "alice", port: 22)),
            .init(id: second, context: .init(remote: "prod", user: "root", port: 2222))
        ])
        #expect(remote[first] == "alice@prod:22")
        #expect(remote[second] == "root@prod:2222")
    }

    @Test func numberingSurvivesClosingReorderingAndNewPeers() {
        let first = UUID(), second = UUID(), third = UUID()
        var history: [UUID: [String: Int]] = [:]
        let label = "Ion · codex"
        let initial = TitleDisambiguator.numberedLabels([first: label, second: label], order: [first, second], history: &history)
        #expect(initial[first] == label + " #1")
        #expect(initial[second] == label + " #2")
        let reordered = TitleDisambiguator.numberedLabels([first: label, second: label], order: [second, first], history: &history)
        #expect(reordered == initial)
        let closed = TitleDisambiguator.numberedLabels([second: label], order: [second], history: &history)
        #expect(closed[second] == label + " #2")
        let added = TitleDisambiguator.numberedLabels([second: label, third: label], order: [third, second], history: &history)
        #expect(added[second] == label + " #2")
        #expect(added[third] == label + " #1")
    }
    @Test @MainActor func tabLabelSurvivesWindowTitleAndFontUpdates() {
        let window = TerminalWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.setActivityTabTitle("Ion · codex")
        window.title = "Ion (Ion · codex)"
        #expect(window.tab.attributedTitle?.string == "Ion · codex")
        window.titlebarFont = NSFont.systemFont(ofSize: 13)
        #expect(window.tab.attributedTitle?.string == "Ion · codex")
        window.titlebarFont = nil
        #expect(window.tab.attributedTitle?.string == "Ion · codex")
    }
    @Test @MainActor func manualTitleRestorationRoundTrip() throws {
        let tree = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SplitTree<Ghostty.SurfaceView>()))
        let color = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TerminalTabColor.none), options: .fragmentsAllowed)
        let data = try JSONSerialization.data(withJSONObject: [
            "surfaceTree": tree, "tabColor": color, "titleOverride": "生产日志"
        ])
        let state = try JSONDecoder().decode(TerminalRestorableState.self, from: data)
        let restored = try JSONDecoder().decode(TerminalRestorableState.self, from: JSONEncoder().encode(state))
        #expect(restored.titleOverride == "生产日志")
        #expect(restored.surfaceTree.isEmpty)
        // Connection/title metadata is runtime-only, never inferred from a saved title.
        #expect(AutomaticTitleContext().title() == "Ion")
    }
}
