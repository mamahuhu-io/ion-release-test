#if os(macOS)
import Darwin
import Foundation

/// One Ion-owned connection. Host aliases alone are not session identities.
struct SSHSession: Identifiable, Equatable, Sendable {
    enum State: String, Sendable {
        case connecting = "Connecting"
        case ready = "Connection available"
        case draining = "Terminal exited · finishing tasks"
        case ended = "Terminal exited"
        case disconnected = "Disconnected"
        case failed = "Connection unavailable"
    }

    let id: UUID
    let alias: String
    let directory: URL
    let createdAt: Date
    var surfaceID: UUID?
    var configurationFile: URL?
    var authenticationEnvironment: [String: String] = [:]
    var authenticationPrelude = ""
    var authenticationCleanup = ""
    var destination: SSHResolvedHost?
    var state: State = .connecting
    var hasEstablishedConnection = false

    var controlPath: String { directory.appendingPathComponent("socket").path }

    var terminalExitPath: String { directory.appendingPathComponent("terminal-exited").path }
    var terminalHasExited: Bool { FileManager.default.fileExists(atPath: terminalExitPath) }
    /// Checked at admission even for copies captured by an older picker or preview.
    var acceptsNewOperations: Bool {
        state == .ready && !terminalHasExited && (try? validateDirectory()) != nil
    }
    var isTerminalEnded: Bool { state == .draining || state == .ended || terminalHasExited }

    /// The local wrapper observes this specific SSH invocation, including custom remote commands.
    /// Remote prompt/command events cannot end the managed session.
    func trackingTerminalExit(_ command: String) throws -> String {
        try validateDirectory()
        let mark = ": > " + Self.shellQuote(terminalExitPath)
        let prefix = authenticationEnvironment.isEmpty ? "" : "/usr/bin/env " + authenticationEnvironment.sorted { $0.key < $1.key }.map { $0.key + "=" + Self.shellQuote($0.value) }.joined(separator: " ") + " "
        let script = "#!/bin/sh\ntrap " + Self.shellQuote(authenticationCleanup + mark) + " EXIT\n" + authenticationPrelude + prefix + command + "\nexit $?\n"
        let wrapper = directory.appendingPathComponent("terminal.sh")
        try Data(script.utf8).write(to: wrapper, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wrapper.path)
        // A simple script path also works in Nushell; nested POSIX quote concatenation does not.
        return "/bin/sh " + Self.shellQuote(wrapper.path)
    }

    static func create(alias: String, root: URL = URL(fileURLWithPath: "/tmp")) throws -> Self {
        guard SSHHostStore.isSafeAlias(alias) else { throw SSHHostStoreError.invalidAlias }
        var template = Array(root.appendingPathComponent("ion-session-XXXXXXXX").path.utf8CString)
        guard let path = mkdtemp(&template) else { throw POSIXError(.EACCES) }
        let directory = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        let session = Self(id: UUID(), alias: alias, directory: directory, createdAt: Date())
        // Darwin's Unix-domain socket path is limited to 104 bytes, including NUL.
        guard session.controlPath.utf8.count < 104 else {
            try? FileManager.default.removeItem(at: directory)
            throw SSHSessionError.controlPathTooLong
        }
        return session
    }

    /// Unlike /dev/null, this file can safely be used by OpenSSH Include.
    func emptyConfiguration() throws -> URL {
        try validateDirectory()
        let file = directory.appendingPathComponent("empty.conf")
        try Data("# Empty Ion configuration; default user config is intentionally isolated.\n".utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// -S has precedence over ControlPath injected by shell integration. Both the
    /// terminfo setup channel and the interactive channel use this same socket.
    var inputCommand: String {
        "ssh -S '\(controlPath)' -o ControlMaster=auto -o ControlPersist=60s -- \(alias)"
    }

    /// A private overlay adds an interactive directory hook without modifying remote startup files.
    func interactiveInputCommand(configFile: URL? = nil) throws -> String {
        let configFile = configFile ?? configurationFile
        let baseCommand = configFile.map {
            "/usr/bin/ssh -F \(Self.shellQuote($0.path)) -S \(Self.shellQuote(controlPath)) -o ControlMaster=auto -o ControlPersist=60s -- \(alias)"
        } ?? inputCommand
        guard destination?.remoteCommand == nil,
              ProcessInfo.processInfo.environment["ION_SFTP_DIRECTORY_FOLLOW"] != "0" else { return try trackingTerminalExit(baseCommand) }
        try validateDirectory()
        let script = SSHDirectoryIntegration.script(alias: alias)
        let lines = script.split(separator: "\n", omittingEmptySubsequences: false).map { Self.shellQuote(String($0)) }.joined(separator: " ")
        let remote = "sh -c \"$(printf '%s\\n' \(lines))\"".replacingOccurrences(of: "%", with: "%%")
        let overlay = directory.appendingPathComponent("interactive.conf")
        // Explicit -F replaces default config loading, so include both original sources in their usual order.
        let userConfig = (configFile ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")).path
        let quotedConfig = "\"" + userConfig.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        let config = "Host *\n    RemoteCommand \(remote)\n    RequestTTY force\nInclude \(quotedConfig)\nInclude /etc/ssh/ssh_config\n"
        try Data(config.utf8).write(to: overlay, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: overlay.path)
        // The remote command performs terminal-type fallback without another authentication/installation channel.
        return try trackingTerminalExit("/usr/bin/ssh -F \(Self.shellQuote(overlay.path)) -S \(Self.shellQuote(controlPath)) -o ControlMaster=auto -o ControlPersist=60s -- \(alias)")
    }

    private static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func validateDirectory() throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(),
              info.st_mode & 0o777 == 0o700 else {
            throw SSHSessionError.invalidDirectory
        }
    }

    func removeDirectory() {
        // Refuse cleanup through symlinks or nonprivate directories.
        guard (try? validateDirectory()) != nil else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

enum SSHSessionError: LocalizedError {
    case controlPathTooLong
    case invalidDirectory
    case connectionUnavailable
    case surfaceAlreadyConnected

    var errorDescription: String? {
        switch self {
        case .controlPathTooLong: L10n.tr("The SSH connection socket path is too long.")
        case .invalidDirectory: L10n.tr("The SSH connection directory is no longer private.")
        case .connectionUnavailable: L10n.tr("This SSH connection is unavailable. Reconnect from SSH Host Manager.")
        case .surfaceAlreadyConnected: L10n.tr("This terminal already has a managed SSH connection. Use a new window.")
        }
    }
}
#endif

#if os(macOS)
/// Session-owned bootstrap; temporary remote files are removed after the interactive shell exits.
enum SSHDirectoryIntegration {
    static func script(alias: String) -> String {
        precondition(SSHHostStore.isSafeAlias(alias))
        return #"""
        if [ "${TERM-}" = xterm-ghostty ] && ! infocmp xterm-ghostty >/dev/null 2>&1; then
          TERM=xterm-256color; export TERM
        fi
        case "${SHELL##*/}" in bash|zsh) ;; *) exec "${SHELL:-/bin/sh}" -il ;; esac
        __ion_umask=$(umask)
        umask 077
        __ion_dir=$(mktemp -d "${TMPDIR:-/tmp}/ion-cwd.XXXXXXXX") || exec "$SHELL" -il
        trap 'rm -rf -- "$__ion_dir"' EXIT
        trap 'exit 129' HUP
        trap 'exit 130' INT
        trap 'exit 143' TERM
        cat > "$__ion_dir/hook" <<'ION_CWD_HOOK'
        __ion_sftp_cwd() { printf '\033]7;kitty-shell-cwd://%s%s\007' '__HOST__' "$PWD"; }
        if [ -n "${BASH_VERSION-}" ]; then
          if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == 'declare -a'* ]]; then
            if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 1) )); then
              PROMPT_COMMAND+=(__ion_sftp_cwd)
            else
              PROMPT_COMMAND[0]="${PROMPT_COMMAND[0]:+${PROMPT_COMMAND[0]}; }__ion_sftp_cwd"
            fi
          else
            PROMPT_COMMAND="${PROMPT_COMMAND:+${PROMPT_COMMAND}; }__ion_sftp_cwd"
          fi
        elif [ -n "${ZSH_VERSION-}" ]; then
          autoload -Uz add-zsh-hook
          add-zsh-hook precmd __ion_sftp_cwd
        fi
        __ion_sftp_cwd
        ION_CWD_HOOK
        case "${SHELL##*/}" in
          bash)
            cat > "$__ion_dir/bashrc" <<'ION_BASH_RC'
        [ ! -r /etc/profile ] || . /etc/profile
        if [ -r "$HOME/.bash_profile" ]; then . "$HOME/.bash_profile"
        elif [ -r "$HOME/.bash_login" ]; then . "$HOME/.bash_login"
        elif [ -r "$HOME/.profile" ]; then . "$HOME/.profile"
        elif [ -r "$HOME/.bashrc" ]; then . "$HOME/.bashrc"
        fi
        . "$__ION_CWD_DIR/hook"
        unset __ION_CWD_DIR
        ION_BASH_RC
            umask "$__ion_umask"
            __ION_CWD_DIR="$__ion_dir" "$SHELL" --rcfile "$__ion_dir/bashrc" -i
            ;;
          zsh)
            for __ion_file in .zshenv .zprofile .zshrc .zlogin; do
              cat > "$__ion_dir/$__ion_file" <<'ION_ZSH_RC'
        ZDOTDIR="$__ION_CWD_ORIGINAL"
        __ion_name=${${(%):-%N}:t}
        [ ! -r "$ZDOTDIR/$__ion_name" ] || source "$ZDOTDIR/$__ion_name"
        __ION_CWD_ORIGINAL=${ZDOTDIR:-$HOME}
        if [[ $__ion_name == .zlogin ]]; then
          source "$__ION_CWD_DIR/hook"
          unset __ION_CWD_DIR __ION_CWD_ORIGINAL __ion_name
        else
          ZDOTDIR="$__ION_CWD_DIR"
        fi
        ION_ZSH_RC
            done
            umask "$__ion_umask"
            __ION_CWD_ORIGINAL="${ZDOTDIR:-$HOME}" __ION_CWD_DIR="$__ion_dir" ZDOTDIR="$__ion_dir" "$SHELL" -il
            ;;
        esac
        __ion_status=$?
        exit "$__ion_status"
        """#.replacingOccurrences(of: "__HOST__", with: alias)
    }
}
#endif
