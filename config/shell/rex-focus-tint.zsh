# shellcheck disable=all  # zsh syntax: shellcheck only understands bash/sh
# Paints an unfocused Rex pane with OSC 11 when Rex reports focus-out. Inside tmux, the window-style hooks in
# stow/tmux/dot-config/tmux/base.conf own pane colors, so this stays off there.
[[ -n ${REX_SESSION:-} && -z ${TMUX:-} ]] || return 0

# The tint is the inactive-pane color of that same tmux config, read from its window-style line with zsh builtins so the
# amber has one definition. With the config or the line missing there is no color to paint, and the module stays off.
_rex_read_tint() {
    emulate -L zsh
    setopt extendedglob
    local conf=${XDG_CONFIG_HOME:-$HOME/.config}/tmux/base.conf line
    [[ -r $conf ]] || return 1
    for line in "${(@f)$(<$conf)}"; do
        if [[ $line == 'set -g window-style "bg='(#b)('#'[0-9a-fA-F](#c6))'"'* ]]; then
            REX_UNFOCUSED_BG=$match[1]
            return 0
        fi
    done
    return 1
}
typeset -g REX_UNFOCUSED_BG
if ! _rex_read_tint; then
    unfunction _rex_read_tint
    return 0
fi
unfunction _rex_read_tint

_rex_focus_out() { printf '\e]11;%s\a' "$REX_UNFOCUSED_BG" >$TTY }
_rex_focus_in() { printf '\e]111\a' >$TTY }
_rex_focus_reports_on() { printf '\e[?1004h' >$TTY }
_rex_focus_reports_off() { printf '\e[?1004l' >$TTY }

# Focus reports go to whatever program holds the terminal, and one that never asked for them reads the sequences as
# typed input. With reports off nothing tells zsh whether the pane keeps focus, so the tint is cleared here, and a pane
# that loses focus while a command runs stays untinted until its next focus change.
_rex_focus_command_start() { printf '\e[?1004l\e]111\a' >$TTY }

zle -N _rex_focus_out
zle -N _rex_focus_in
zle -N _rex_focus_reports_on
zle -N _rex_focus_reports_off
for _rex_keymap in emacs viins vicmd; do
    bindkey -M "$_rex_keymap" '\e[O' _rex_focus_out
    bindkey -M "$_rex_keymap" '\e[I' _rex_focus_in
done
unset _rex_keymap

# An incremental search and a completion menu end when a key they don't own arrives, and a focus report is one. Reports
# stay off while either runs, so a focus change in that time does not move the tint.
_rex_completion_widgets=(expand-or-complete complete-word menu-complete menu-expand-or-complete reverse-menu-complete
    expand-or-complete-prefix menu-select)
for _rex_widget in $_rex_completion_widgets; do
    eval "_rex_modal-$_rex_widget() { _rex_focus_reports_off; zle _rex_orig-$_rex_widget; local rc=\$?; _rex_focus_reports_on; return \$rc }"
done
unset _rex_widget

# Each compinit redefines these widgets and each plugin wraps them when it loads, so they are wrapped once, at the first
# prompt, when every one of those has run. Wrapping a widget twice would make the wrapper call itself.
typeset -gA _rex_wrapped
_rex_wrap_completion_widgets() {
    local widget
    for widget in $_rex_completion_widgets; do
        (( ${+widgets[$widget]} )) || continue
        [[ -z ${_rex_wrapped[$widget]:-} ]] || continue
        zle -A "$widget" "_rex_orig-$widget"
        zle -N "$widget" "_rex_modal-$widget"
        _rex_wrapped[$widget]=1
    done
}
zle -N _rex_wrap_completion_widgets

autoload -Uz add-zle-hook-widget add-zsh-hook
add-zle-hook-widget isearch-update _rex_focus_reports_off
add-zle-hook-widget isearch-exit _rex_focus_reports_on
add-zle-hook-widget line-init _rex_wrap_completion_widgets
add-zle-hook-widget line-init _rex_focus_reports_on
add-zsh-hook preexec _rex_focus_command_start
