# Ion directory hints: current interactive Bash 4.4+/Zsh only; no files written.
# Run ion_cwd_off to remove these hooks. Reports are advisory, never commands.
__ion_cwd_install() {
  if [ -n "${TMUX-}${STY-}" ]; then
    printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=c3VzcGVuZGVk\007'
    printf '%s\n' 'Ion: directory reporting is disabled inside tmux/screen.'
    return 0
  fi
  if [ -n "${BASH_VERSION-}" ]; then
    if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
      printf '%s\n' 'Ion: Bash 4.4+ or Zsh is required.'; return 0
    fi
    for __ion_cwd_variable in PROMPT_COMMAND PS0; do
      __ion_cwd_attributes=$(declare -p "$__ion_cwd_variable" 2>/dev/null)
      __ion_cwd_attributes=${__ion_cwd_attributes#declare }
      __ion_cwd_attributes=${__ion_cwd_attributes%% *}
      case $__ion_cwd_attributes in *r*) printf '%s\n' 'Ion: read-only prompt settings are preserved.'; return 0 ;; esac
    done
    unset __ion_cwd_variable __ion_cwd_attributes
  elif [ -z "${ZSH_VERSION-}" ]; then
    printf '%s\n' 'Ion: use an interactive Bash 4.4+ or Zsh prompt.'; return 0
  fi
  case $- in *i*) ;; *) printf '%s\n' 'Ion: use an interactive prompt.'; return 0 ;; esac
  command -v base64 >/dev/null 2>&1 || { printf '%s\n' 'Ion: base64 is required.'; return 0; }
  if typeset -f ion_cwd_off >/dev/null 2>&1; then
    [ "${__ion_cwd_owner-}" = ion-v1 ] || { printf '%s\n' 'Ion: existing ion_cwd_off is preserved.'; return 0; }
    ion_cwd_off
  fi
  if typeset -f __ion_cwd_prompt >/dev/null 2>&1 || typeset -f __ion_cwd_busy >/dev/null 2>&1; then
    printf '%s\n' 'Ion: existing hook functions are preserved.'; return 0
  fi
  __ion_cwd_owner=ion-v1
  __ion_cwd_prompt() {
    local __ion_cwd_status=$?
    if [ -n "${TMUX-}${STY-}" ]; then
      printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=c3VzcGVuZGVk\007'
    else
      printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=%s\007' "$(printf 'cwd:%s' "$PWD" | command base64 | command tr -d '\r\n')"
    fi
    if [ -n "${BASH_VERSION-}" ]; then return "$__ion_cwd_status"; fi
    return 0
  }
  __ion_cwd_busy() { printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=YnVzeQ==\007'; return 0; }
  if [ -n "${BASH_VERSION-}" ]; then
    __ion_cwd_pc_was_set=${PROMPT_COMMAND+x}
    __ion_cwd_pc_was_array=0
    case $(declare -p PROMPT_COMMAND 2>/dev/null) in *"-a"*) __ion_cwd_pc_was_array=1 ;; esac
    PS0=$'\033]1337;SetUserVar=IonCwd_@ION_NONCE@=YnVzeQ==\007'${PS0-}
    __ion_cwd_legacy=0
    if [ "${BASH_VERSINFO[0]}" -lt 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -lt 1 ]; }; then
      # Bash before 5.1 executes only element zero, even if this is an array.
      # Append on a new line so a user's trailing comment cannot swallow us.
      __ion_cwd_legacy=1
      __ion_cwd_first_was_set=${PROMPT_COMMAND[0]+x}
      if [ "$__ion_cwd_pc_was_array" -eq 1 ]; then
        PROMPT_COMMAND[0]=${PROMPT_COMMAND[0]-}$'\n__ion_cwd_prompt'
      else
        PROMPT_COMMAND=${PROMPT_COMMAND-}$'\n__ion_cwd_prompt'
      fi
    else
      PROMPT_COMMAND+=(__ion_cwd_prompt)
    fi
    ion_cwd_off() {
      local __ion_cwd_item
      if [ "$__ion_cwd_legacy" -eq 1 ]; then
        case ${PROMPT_COMMAND[0]-} in *$'\n__ion_cwd_prompt')
          __ion_cwd_item=${PROMPT_COMMAND[0]%$'\n__ion_cwd_prompt'}
          if [ "$__ion_cwd_pc_was_array" -eq 1 ]; then PROMPT_COMMAND[0]=$__ion_cwd_item
          else PROMPT_COMMAND=$__ion_cwd_item; fi
          if [ -z "${PROMPT_COMMAND[0]}" ] && [ -z "$__ion_cwd_first_was_set" ]; then
            unset 'PROMPT_COMMAND[0]'
            if [ "${#PROMPT_COMMAND[@]}" -eq 0 ] && [ "$__ion_cwd_pc_was_array" -eq 0 ]; then unset PROMPT_COMMAND; fi
          fi
          ;;
        esac
      else
        for __ion_cwd_item in "${!PROMPT_COMMAND[@]}"; do
          if [ "${PROMPT_COMMAND[$__ion_cwd_item]}" = __ion_cwd_prompt ]; then unset 'PROMPT_COMMAND[__ion_cwd_item]'; fi
        done
        if [ "${#PROMPT_COMMAND[@]}" -eq 0 ] && [ -z "$__ion_cwd_pc_was_set" ] && [ "$__ion_cwd_pc_was_array" -eq 0 ]; then unset PROMPT_COMMAND
        elif [ "$__ion_cwd_pc_was_array" -eq 0 ] && [ "${#PROMPT_COMMAND[@]}" -eq 1 ]; then
          __ion_cwd_item=${PROMPT_COMMAND[0]}; unset PROMPT_COMMAND; PROMPT_COMMAND=$__ion_cwd_item
        fi
      fi
      case ${PS0-} in $'\033]1337;SetUserVar=IonCwd_@ION_NONCE@=YnVzeQ==\007'*) PS0=${PS0#*$'\007'} ;; esac
      printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=ZGlzYWJsZWQ=\007'
      unset -f __ion_cwd_prompt __ion_cwd_busy ion_cwd_off
      unset __ion_cwd_pc_was_set __ion_cwd_pc_was_array __ion_cwd_owner __ion_cwd_legacy __ion_cwd_first_was_set
    }
  else
    precmd_functions+=(__ion_cwd_prompt)
    preexec_functions+=(__ion_cwd_busy)
    ion_cwd_off() {
      precmd_functions=(${precmd_functions:#__ion_cwd_prompt})
      preexec_functions=(${preexec_functions:#__ion_cwd_busy})
      printf '\033]1337;SetUserVar=IonCwd_@ION_NONCE@=ZGlzYWJsZWQ=\007'
      unset __ion_cwd_owner
      unfunction __ion_cwd_prompt __ion_cwd_busy ion_cwd_off
    }
  fi
  __ion_cwd_prompt
}
__ion_cwd_install
unset -f __ion_cwd_install
