# Bind only the original local PTY; inherited metadata in another terminal is ignored.
if ($env.ION_SSH_BRIDGE? | default "" | is-not-empty) {
  let helper = (($env.ION_RESOURCES_DIR? | default "") | path join "shell-integration" "ssh" "prepare.sh")
  if ($helper | path exists) { ^/bin/sh $helper --bind | complete | ignore }
}

# Ion shell integration
export module ion {
  def has_feature [feature: string] {
    $feature in ($env.ION_SHELL_FEATURES | default "" | split row ',')
  }

  # Wrap `ssh` with Ion TERMINFO support
  export def --wrapped ssh [...args] {
    let bridge = ($env.ION_SSH_BRIDGE? | default "")
    let helper = (($env.ION_RESOURCES_DIR? | default "") | path join "shell-integration" "ssh" "prepare.sh")
    if ($bridge | is-not-empty) and ($helper | path exists) {
      let prepared = (^/bin/sh $helper ...$args err> /dev/stderr | complete)
      if $prepared.exit_code == 0 {
        ^/bin/sh ($prepared.stdout | str trim)
        return
      } else if $prepared.exit_code != 1 {
        ^/bin/sh -c $"exit ($prepared.exit_code)"
        return
      }
    }
    mut ssh_env = {}
    mut ssh_opts = []

    # `ssh-env`: use xterm-256color and propagate COLORTERM/TERM_PROGRAM vars
    if (has_feature "ssh-env") {
      $ssh_env.TERM = "xterm-256color"
      $ssh_opts = [
        "-o" "SetEnv COLORTERM=truecolor"
        "-o" "SendEnv TERM_PROGRAM TERM_PROGRAM_VERSION"
      ]
    }

    # `ssh-terminfo`: auto-install xterm-ghostty terminfo on remote hosts
    if (has_feature "ssh-terminfo") {
      let ion = ($env.ION_BIN_DIR? | default "") | path join "ion"

      let ssh_cfg = ^ssh -G ...$args
        | lines
        | parse "{key} {value}"
        | where key in ["user" "hostname"]
        | select key value
        | transpose -rd
        | default {user: $env.USER hostname: "localhost"}
      let ssh_id = $"($ssh_cfg.user)@($ssh_cfg.hostname)"

      if (^$ion "+ssh-cache" $"--host=($ssh_id)" | complete | $in.exit_code == 0) {
        $ssh_env.TERM = "xterm-ghostty"
      } else {
        $ssh_env.TERM = "xterm-256color"

        let terminfo = try {
          ^infocmp -0 -x xterm-ghostty
        } catch {
          print -e "infocmp failed, using xterm-256color"
        }

        if ($terminfo | is-not-empty) {
          print $"Setting up xterm-ghostty terminfo on ($ssh_cfg.hostname)..."

          let ctrl_path = (
            mktemp -td $"ion-ssh-($ssh_cfg.user).XXXXXX"
            | path join "socket"
          )

          let remote_args = $ssh_opts ++ [
            "-o" "ControlMaster=yes"
            "-o" $"ControlPath=($ctrl_path)"
            "-o" "ControlPersist=60s"
          ] ++ $args

          $terminfo | ^ssh ...$remote_args '
            infocmp xterm-ghostty >/dev/null 2>&1 && exit 0
            command -v tic >/dev/null 2>&1 || exit 1
            mkdir -p ~/.terminfo 2>/dev/null && tic -x - 2>/dev/null && exit 0
            exit 1'
          | complete
          | if $in.exit_code == 0 {
            ^$ion "+ssh-cache" $"--add=($ssh_id)" e>| print -e
            $ssh_env.TERM = "xterm-ghostty"
            $ssh_opts = ($ssh_opts ++ ["-o" $"ControlPath=($ctrl_path)"])
          } else {
            print -e "terminfo install failed, using xterm-256color"
          }
        }
      }
    }
    let ssh_args = $ssh_opts ++ $args
    with-env $ssh_env {
      ^ssh ...$ssh_args
    }
  }

  # Wrap `sudo` to preserve Ion's TERMINFO environment variable
  export def --wrapped sudo [...args] {
    mut sudo_args = $args

    if (has_feature "sudo") {
      # Extract just the sudo options (before the command)
      let sudo_options = (
        $args | take until {|arg|
          not (($arg | str starts-with "-") or ($arg | str contains "="))
        }
      )

      # Prepend TERMINFO preservation flag if not using sudoedit
      if (not ("-e" in $sudo_options or "--edit" in $sudo_options)) {
        $sudo_args = ($args | prepend "--preserve-env=TERMINFO")
      }
    }

    ^sudo ...$sudo_args
  }
}

# Clean up XDG_DATA_DIRS by removing ION_SHELL_INTEGRATION_XDG_DIR
if 'ION_SHELL_INTEGRATION_XDG_DIR' in $env {
  if 'XDG_DATA_DIRS' in $env {
    $env.XDG_DATA_DIRS = ($env.XDG_DATA_DIRS | str replace $"($env.ION_SHELL_INTEGRATION_XDG_DIR):" "")
  }
  hide-env ION_SHELL_INTEGRATION_XDG_DIR
}
