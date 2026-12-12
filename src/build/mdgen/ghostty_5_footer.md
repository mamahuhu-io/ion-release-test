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

**XDG_CONFIG_HOME**

: Default location for configuration files.

**$HOME/Library/Application Support/io.mamahuhu.ion**

: **MACOS ONLY** default location for configuration files. This location takes
precedence over the XDG environment locations.

# BUGS

Ion help and support: <https://ion.mamahuhu.io/docs>

# AUTHOR

Mitchell Hashimoto <m@mitchellh.com>
Ghostty contributors <https://github.com/ghostty-org/ghostty/graphs/contributors>

# SEE ALSO

**ion(1)**
