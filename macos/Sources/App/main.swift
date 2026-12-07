import AppKit
import Cocoa
import GhosttyKit

// Session-agent cleanup verifies executable and socket arguments before targeting a PID.
if CommandLine.arguments.dropFirst().first == "--ion-ssh-clean-agent" {
    guard CommandLine.arguments.count == 3 else { exit(1) }
    let session = SSHSession(id: UUID(), alias: "cleanup", directory: URL(fileURLWithPath: CommandLine.arguments[2]), createdAt: Date())
    SSHAskpassWire.stopKeyAgent(session); exit(0)
}

// A dedicated, headless askpass mode must run before terminal/GUI initialization.
if CommandLine.arguments.dropFirst().first == "--ion-ssh-askpass" {
    guard CommandLine.arguments.count == 3 else { exit(1) }
    guard let path = ProcessInfo.processInfo.environment["ION_SSH_ASKPASS_SOCKET"] else { exit(1) }
    do {
        let answer = try SSHAskpassWire.client(path: path, challenge: CommandLine.arguments[2])
        FileHandle.standardOutput.write(Data((answer + "\n").utf8)); exit(0)
    } catch { exit(1) }
}

// Initialize Ghostty global state. We do this once right away because the
// CLI APIs require it and it lets us ensure it is done immediately for the
// rest of the app.
if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
    Ghostty.logger.critical("ghostty_init failed")

    // We also write to stderr if this is executed from the CLI or zig run
    switch Ghostty.launchSource {
    case .cli, .zig_run:
        let stderrHandle = FileHandle.standardError
        stderrHandle.write(
            "Ion failed to initialize! If you're executing Ion from the command line\n" +
            "then this is usually because an invalid action or multiple actions were specified.\n" +
            "Actions start with the `+` character.\n\n" +
            "View all available actions by running `ion +help`.\n")
        exit(1)

    case .app:
        // For the app we exit immediately. We should handle this case more
        // gracefully in the future.
        exit(1)
    }
}

// This will run the CLI action and exit if one was specified. A CLI
// action is a command starting with a `+`, such as `ion +boo`.
ghostty_cli_try_action()

L10n.configure()
#if DEBUG && ION_DAV_TESTING
if CommandLine.arguments.contains("--ion-p6-webdav-ui"),
   Bundle.main.bundleIdentifier == "io.mamahuhu.ion.debug" {
    MainActor.assumeIsolated { SSHWebDAVAcceptance.run() }
    exit(0)
}
#endif
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
