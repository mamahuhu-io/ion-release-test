#!/bin/sh
# Print a prepared local script path only. Vault unlock uses local system UI; SSH authentication uses the terminal.
# Status 1: unsupported / explicitly allowed fallback. Other failures must not run standard SSH.
# Unsupported invocations return nonzero so the existing SSH wrapper keeps its behavior.
source=external
if [ "${1-}" = --ion-vault ]; then
    [ "$#" = 2 ] || { printf '%s\n' 'Usage: ssh --ion-vault alias' >&2; exit 2; }
    source=vault
    shift
fi
[ "$#" = 1 ] || exit 1
# Explicit vault requests must never become a normal OpenSSH invocation.
unsupported() { if [ "$source" = vault ]; then exit 2; else exit 1; fi; }
[ -z "${SSH_CONNECTION-}${SSH_TTY-}" ] || unsupported
[ -t 0 ] || unsupported
bridge=${ION_SSH_BRIDGE-}
case "$bridge" in /tmp/ion-session-*|/private/tmp/ion-session-*) ;; *) unsupported ;; esac
[ -d "$bridge" ] && [ ! -L "$bridge" ] || unsupported
umask 077
terminal_tty=$(tty) || unsupported
if [ "$1" = --bind ]; then
    # Preserve the first shell's PTY when descendants inherit this environment.
    (set -C; printf '%s' "$terminal_tty" > "$bridge/terminal-tty") 2>/dev/null || :
    exit 0
fi
case "$1" in ''|-*|*[!a-zA-Z0-9._-]*) unsupported ;; esac
[ "$(cat "$bridge/terminal-tty" 2>/dev/null)" = "$terminal_tty" ] || unsupported
request=$(mktemp -d "$bridge/.pending-XXXXXXXX") || exit 2
cleanup() { [ -z "$request" ] || rm -rf -- "$request"; }
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
if [ "$source" = vault ]; then
    printf 'vault:%s' "$1" > "$request/alias" || exit 2
else
    printf '%s' "$1" > "$request/alias" || exit 2
fi
ready="$bridge/request-${request##*-}"
mv -- "$request" "$ready" || exit 2
request=$ready
count=0
stage=preparing
notice=0
total=0
while [ "$total" -lt 2520 ]; do
    if [ -f "$request/failure" ]; then
        case "$(cat "$request/failure" 2>/dev/null)" in
            cancelled) printf '%s\n' 'Ion SSH connection cancelled.' >&2 ;;
            timed-out) printf '%s\n' 'Ion SSH connection timed out. Retry to unlock and connect.' >&2 ;;
            *) printf '%s\n' 'Ion could not prepare this SSH connection. Retry or review SSH Host Manager.' >&2 ;;
        esac
        exit 2
    fi
    if [ -f "$request/response" ]; then
        script=$(cat "$request/response") || exit 2
        case "$script" in /tmp/ion-session-*/terminal.sh|/private/tmp/ion-session-*/terminal.sh) ;; *) exit 2 ;; esac
        [ -f "$script" ] && [ ! -L "$script" ] || exit 2
        : > "$request/accepted" || exit 2
        request='' # The application owns acknowledged request cleanup.
        printf '%s\n' "$script"
        exit 0
    fi
    [ -d "$request" ] || exit 2
    [ ! -f "$request/fallback" ] || unsupported
    next=$(cat "$request/state" 2>/dev/null) || next=preparing
    case "$next" in authenticating|preparing) ;; *) next=preparing ;; esac
    if [ "$next" != "$stage" ]; then stage=$next; count=0; fi
    if [ "$stage" = authenticating ]; then
        if [ "$notice" -eq 0 ]; then
            printf '%s\n' 'Ion: waiting for SSH vault unlock…' >&2
            notice=1
        fi
        [ "$count" -lt 2400 ] || break
    else
        [ "$count" -lt 60 ] || break
    fi
    sleep 0.05
    count=$((count + 1))
    total=$((total + 1))
done
printf '%s\n' 'Ion SSH connection timed out. No fallback connection was started.' >&2
exit 2
