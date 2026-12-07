# Ion directory bootstrap v1: session-owned temporary startup, no profile edits.
__ion_umask=$(umask)
__ion_dir=
__ion_plain_shell() {
  @ION_FAILURE@
  trap - EXIT HUP INT TERM
  [ -z "$__ion_dir" ] || rm -rf -- "$__ion_dir"
  umask "$__ion_umask"
  exec "${SHELL:-/bin/sh}" -il
}
case "${SHELL##*/}" in bash|zsh) ;; *) __ion_plain_shell ;; esac
umask 077
__ion_dir=$(mktemp -d "${TMPDIR:-/tmp}/ion-cwd.XXXXXXXX") || __ion_plain_shell
trap 'rm -rf -- "$__ion_dir"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
cat > "$__ion_dir/hook" <<'ION_CWD_HOOK' || __ion_plain_shell
@ION_HOOK@
if [ -z "${TMUX-}${STY-}" ] && [ "${__ion_cwd_owner-}" != ion-v1 ]; then
  @ION_FAILURE@
fi
ION_CWD_HOOK
case "${SHELL##*/}" in
  bash)
    cat > "$__ion_dir/bashrc" <<'ION_BASH_RC' || __ion_plain_shell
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
      cat > "$__ion_dir/$__ion_file" <<'ION_ZSH_RC' || __ion_plain_shell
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
