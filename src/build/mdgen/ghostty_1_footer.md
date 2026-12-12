# FILES

_\$XDG_CONFIG_HOME/ion/config_

: Location of the default configuration file.

_\$HOME/Library/Application Support/io.mamahuhu.ion/config_

: **On macOS**, location of the default configuration file. This location takes
precedence over the XDG environment locations.

The native Windows WinUI app uses
`%LOCALAPPDATA%\Ion\Windows\settings.json` by default, or the directory selected
with `--data-dir`. It has its own settings model; the configuration-file options
in this manual describe the shared core and macOS/GTK host integration.

# ENVIRONMENT

**TERM**

: Defaults to `xterm-ghostty`. Can be configured with the `term` configuration option.

**ION_RESOURCES_DIR**

: Where the Ion resources can be found.

**XDG_CONFIG_HOME**

: Default location for configuration files.

**$HOME/Library/Application Support/io.mamahuhu.ion**

: **MACOS ONLY** default location for configuration files. This location takes
precedence over the XDG environment locations.

**ION_LOG**

: The `ION_LOG` environment variable can be used to control which
destinations receive logs. Ion currently defines two destinations:

: - `stderr` - logging to `stderr`.
: - `macos` - logging to macOS's unified log (has no effect on non-macOS platforms).

: Combine values with a comma to enable multiple destinations. Prefix a
destination with `no-` to disable it. Enabling and disabling destinations
can be done at the same time. Setting `ION_LOG` to `true` will enable all
destinations. Setting `ION_LOG` to `false` will disable all destinations.

# BUGS

Ion help and support: <https://ion.mamahuhu.io/docs>

# AUTHOR

Mitchell Hashimoto <m@mitchellh.com>
Ghostty contributors <https://github.com/ghostty-org/ghostty/graphs/contributors>

# SEE ALSO

**ion(5)**
