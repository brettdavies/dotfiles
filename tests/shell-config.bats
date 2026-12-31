#!/usr/bin/env bats
# Tests for shell configuration files (profile, zshenv, bashrc, zshrc)
#
# Run: bats tests/shell-config.bats
#
# `run !` below asserts a command fails. Bats keeps pre-1.5 `run` semantics
# until a suite opts in, so the declaration is what enables the flag form
# rather than a newer bats: 1.14 still warns BW02 without it.
bats_require_minimum_version 1.5.0

load lib/platform

STOW_DIR="$BATS_TEST_DIRNAME/../stow"
CONFIG_DIR="$BATS_TEST_DIRNAME/../config/shell"

# ---------------------------------------------------------------------------
# Shellcheck
# ---------------------------------------------------------------------------

@test "dot-profile passes shellcheck" {
  if ! command -v shellcheck >/dev/null 2>&1; then
    skip "shellcheck not installed"
  fi
  run shellcheck --shell=bash --exclude=SC1090,SC1091 "$STOW_DIR/shell/dot-profile"
  [ "$status" -eq 0 ]
}

@test "caches.sh passes shellcheck" {
  if ! command -v shellcheck >/dev/null 2>&1; then
    skip "shellcheck not installed"
  fi
  run shellcheck --shell=bash "$CONFIG_DIR/caches.sh"
  [ "$status" -eq 0 ]
}

@test "all config/shell/*.sh pass shellcheck" {
  if ! command -v shellcheck >/dev/null 2>&1; then
    skip "shellcheck not installed"
  fi
  run shellcheck --shell=bash "$CONFIG_DIR"/*.sh
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Syntax validation (both shells)
# ---------------------------------------------------------------------------

@test "dot-bashrc has valid bash syntax" {
  run bash -n "$STOW_DIR/bash/dot-bashrc"
  [ "$status" -eq 0 ]
}

@test "dot-zshrc has valid zsh syntax" {
  run zsh -n "$STOW_DIR/zsh/dot-zshrc"
  [ "$status" -eq 0 ]
}

@test "dot-zshenv has valid zsh syntax" {
  run zsh -n "$STOW_DIR/zsh/dot-zshenv"
  [ "$status" -eq 0 ]
}

@test "dot-zprofile has valid zsh syntax" {
  run zsh -n "$STOW_DIR/zsh/dot-zprofile"
  [ "$status" -eq 0 ]
}

# shell-functions carries no .sh suffix, so it falls outside both the
# `$CONFIG_DIR/*.sh` shellcheck glob above and scripts/lint-shell's target list.
# Nothing else parses it, and a syntax error there takes out every helper it
# defines in both interactive shells at once.
@test "shell-functions has valid bash syntax" {
  run bash -n "$CONFIG_DIR/shell-functions"
  [ "$status" -eq 0 ]
}

@test "shell-functions has valid zsh syntax" {
  run zsh -n "$CONFIG_DIR/shell-functions"
  [ "$status" -eq 0 ]
}

# Parsing is not defining: a helper guarded on a command the host lacks, or
# silently dropped in an edit, still leaves the file syntactically valid.
@test "sourcing shell-functions defines every interactive helper" {
  run bash -c '. "$1" || exit 1
    for fn in y _osc7_report_directory ollama-update bu cdc; do
      typeset -f "$fn" >/dev/null || { echo "not defined: $fn"; exit 1; }
    done
    echo OK' _ "$CONFIG_DIR/shell-functions"
  [ "$status" -eq 0 ]
  [ "$output" = "OK" ]
}

# claude is stubbed as a function, not a file on PATH: startup files and
# BASH_ENV move ~/.local/bin to the front of PATH, which would run the real one.
@test "cdc continues the last claude session with permission prompts off, in bash and zsh" {
  local script='claude() { printf "%s|" "$@"; }; . "$1"; cdc --model opus "two words"'
  run env -u BASH_ENV bash -c "$script" _ "$CONFIG_DIR/shell-functions"
  [ "$status" -eq 0 ]
  [ "$output" = "--dangerously-skip-permissions|--continue|--model|opus|two words|" ]
  run zsh -f -c "$script" _ "$CONFIG_DIR/shell-functions"
  [ "$status" -eq 0 ]
  [ "$output" = "--dangerously-skip-permissions|--continue|--model|opus|two words|" ]
}

# Regression: macOS path_helper (run by /etc/zprofile) rebuilds PATH with the
# system dirs first, demoting keg-only Homebrew Ruby behind /usr/bin so Bundler
# falls back to system Ruby 2.6 / Bundler 1.x. dot-zprofile must re-assert the
# keg-only Ruby bin + gem binstubs, not just $HOMEBREW_PREFIX/bin.
@test "dot-zprofile re-asserts keg-only Homebrew Ruby ahead of system Ruby" {
  require_macos "path_helper is Apple's"
  bp="${HOMEBREW_PREFIX:-$(brew --prefix 2>/dev/null)}"
  [ -n "$bp" ] || skip "no Homebrew prefix"
  [ -d "$bp/opt/ruby/bin" ] || skip "keg-only Homebrew Ruby not installed"
  # Reproduce the post-path_helper order (/usr/bin AHEAD of the demoted Ruby
  # dirs), source the repair, and confirm bundle resolves under Homebrew.
  run zsh -c "
    export HOMEBREW_PREFIX='$bp'
    path=(/usr/bin '$bp/opt/ruby/bin' '$bp'/lib/ruby/gems/*/bin(N))
    source '$STOW_DIR/zsh/dot-zprofile'
    command -v bundle
  "
  [ "$status" -eq 0 ]
  [[ "$output" == "$bp"/* ]] || {
    echo "bundle resolved to '$output' (expected under $bp)"
    false
  }
}

# path_helper also pushes ~/.local/bin behind /usr/bin, and the Homebrew repair
# lands Homebrew ahead of it, which leaves Homebrew's gh shadowing the merge-guard
# wrapper in every macOS terminal. A uname stub runs the Darwin branch anywhere.
@test "dot-zprofile puts ~/.local/bin back ahead of Homebrew and /usr/bin" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  local stub="$BATS_TEST_TMPDIR/stub" brew="$BATS_TEST_TMPDIR/brew"
  mkdir -p "$stub" "$brew/bin" "$brew/sbin"
  stub_uname "$stub"
  # The order path_helper leaves: system dirs first, then the inherited PATH.
  STUB_UNAME=Darwin run zsh -fc "
    export HOMEBREW_PREFIX='$brew'
    path=('$stub' /usr/local/bin /usr/bin /bin /usr/sbin /sbin \"\$HOME/.local/bin\" '$brew/bin' '$brew/sbin')
    source '$STOW_DIR/zsh/dot-zprofile'
    print -r -- \"\$PATH\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == "$HOME/.local/bin:$brew/bin:$brew/sbin:"* ]] || {
    echo "expected ~/.local/bin, then the Homebrew pair, at the front; got:"
    echo "$output"
    false
  }
}

# Regression: bash and non-login shells (the pre-push bats run, cron, editor
# shell tools) demote keg-only Homebrew Ruby behind /usr/bin too, but never
# source dot-zprofile. config/shell/local-paths.sh must FORCE the Ruby bin to
# the front (remove-then-prepend); an add-if-absent guard skips when the dir is
# already present-but-demoted, leaving system Ruby 2.6 / Bundler 1.x winning.
@test "local-paths.sh promotes keg-only Homebrew Ruby ahead of system Ruby in bash" {
  require_macos "path_helper is Apple's"
  bp="${HOMEBREW_PREFIX:-$(brew --prefix 2>/dev/null)}"
  [ -n "$bp" ] || skip "no Homebrew prefix"
  [ -d "$bp/opt/ruby/bin" ] || skip "keg-only Homebrew Ruby not installed"
  # Reproduce the demoted order (/usr/bin AHEAD of an already-present Ruby bin),
  # source the repair in bash, and confirm bundle resolves under Homebrew.
  run bash -c "
    export PATH='/usr/bin:/bin:$bp/opt/ruby/bin:/usr/local/bin'
    . '$CONFIG_DIR/local-paths.sh'
    command -v bundle
  "
  [ "$status" -eq 0 ]
  [[ "$output" == "$bp"/* ]] || {
    echo "bundle resolved to '$output' (expected under $bp)"
    false
  }
}

@test "dot-profile has valid bash syntax" {
  run bash -n "$STOW_DIR/shell/dot-profile"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# .zshenv: non-interactive entry point
# ---------------------------------------------------------------------------

@test "zshenv sources .profile" {
  grep -q '\.profile' "$STOW_DIR/zsh/dot-zshenv"
}

@test "zshenv uses DOTFILES_SHELL_DIR sentinel guard" {
  grep -q 'DOTFILES_SHELL_DIR' "$STOW_DIR/zsh/dot-zshenv"
}

# ssh runs each `Match exec` test in the SSH config as `$SHELL -c '<test>'`, once per test on every ssh.
@test "zshenv skips the profile only for a command opening with the ssh Match exec marker" {
  command -v zsh >/dev/null 2>&1 || skip "zsh is not installed"
  home="$BATS_TEST_TMPDIR/home"
  log="$BATS_TEST_TMPDIR/profile.log"
  mkdir -p "$home"
  ln -s "$STOW_DIR/zsh/dot-zshenv" "$home/.zshenv"
  printf 'echo read >>"%s"\n' "$log" >"$home/.profile"

  run -0 env HOME="$home" ZDOTDIR="$home" zsh -c ': ssh-match-exec; test 1 = 1 && echo ran'
  [ "$output" = ran ]
  run -1 env HOME="$home" ZDOTDIR="$home" zsh -c ': ssh-match-exec; test 1 = 2'
  [ ! -e "$log" ]

  run -0 env HOME="$home" ZDOTDIR="$home" zsh -c 'test 1 = 1'
  run -0 env HOME="$home" ZDOTDIR="$home" zsh -c 'true; : ssh-match-exec; true'
  run -0 env HOME="$home" ZDOTDIR="$home" zsh -c ': ssh-match-exec true'
  [ "$(wc -l <"$log")" -eq 3 ]
}

# ---------------------------------------------------------------------------
# Interactive guards
# ---------------------------------------------------------------------------

@test "bashrc has interactive guard" {
  # POSIX pattern: case $- in *i*) ;; *) return;; esac
  grep -q 'case \$- in' "$STOW_DIR/bash/dot-bashrc"
}

@test "zshrc has interactive guard" {
  grep -q '\[\[ \$- == \*i\* \]\] || return' "$STOW_DIR/zsh/dot-zshrc"
}

@test "zshrc loads zstat and leaves stat to the system binary" {
  local line
  line=$(grep -E '^[^#]*zmodload[^#]*zsh/stat' "$STOW_DIR/zsh/dot-zshrc")
  [ -n "$line" ]
  run zsh -f -c "$line; whence -w stat zstat"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "stat: command" ]
  [ "${lines[1]}" = "zstat: builtin" ]
}

@test "zshrc leaves compinit to oh-my-zsh" {
  # A second compinit replaces the completion table oh-my-zsh built, dropping
  # every completion registered after its dump was read.
  local calls
  calls=$(grep -n 'compinit' "$STOW_DIR/zsh/dot-zshrc" | grep -Ev '^[0-9]+:[[:space:]]*#' || true)
  [ -z "$calls" ] || {
    echo "dot-zshrc calls compinit; oh-my-zsh already runs it:"
    echo "$calls"
    return 1
  }
}

# ---------------------------------------------------------------------------
# .profile: sourcing order (PATH before secrets)
# ---------------------------------------------------------------------------

@test "profile sources Homebrew before secrets" {
  brew_line=$(grep -n 'brew shellenv\|Homebrew\|linuxbrew' "$STOW_DIR/shell/dot-profile" | head -1 | cut -d: -f1)
  secrets_line=$(grep -n '\.secrets' "$STOW_DIR/shell/dot-profile" | head -1 | cut -d: -f1)
  # Homebrew setup must come before secrets sourcing
  [ -n "$brew_line" ] && [ -n "$secrets_line" ] && [ "$brew_line" -lt "$secrets_line" ]
}

# ---------------------------------------------------------------------------
# No hardcoded paths
# ---------------------------------------------------------------------------

@test "no hardcoded /Users/ paths in shell configs" {
  run grep -r "/Users/" "$STOW_DIR/shell/" "$STOW_DIR/bash/" "$STOW_DIR/zsh/" "$CONFIG_DIR/"
  [ "$status" -eq 1 ] # grep exits 1 when no match
}

# ---------------------------------------------------------------------------
# Cross-platform: Homebrew path detection
# ---------------------------------------------------------------------------

@test "profile handles both macOS and Linux Homebrew paths" {
  grep -q '/opt/homebrew' "$STOW_DIR/shell/dot-profile"
  grep -q 'linuxbrew' "$STOW_DIR/shell/dot-profile"
}

# ---------------------------------------------------------------------------
# config/shell/qmd.sh: QMD_REMOTE_URL owned here, not in dot-profile
# ---------------------------------------------------------------------------

@test "qmd.sh exports the daemon URL" {
  grep -q '^  export QMD_REMOTE_URL=http://127.0.0.1:7832$' "$CONFIG_DIR/qmd.sh"
}

@test "qmd.sh guards its exports to Linux" {
  grep -qE '\[ "\$\(uname\)" = "Linux" \]' "$CONFIG_DIR/qmd.sh"
  grep -qE '^[[:space:]]+export QMD_LOW_VRAM=1$' "$CONFIG_DIR/qmd.sh"
}

@test "dot-profile no longer exports QMD_REMOTE_URL (owned by config/shell/qmd.sh)" {
  run ! grep -q 'QMD_REMOTE_URL' "$STOW_DIR/shell/dot-profile"
}

@test "qmd.sh sets QMD_REMOTE_URL on Linux and leaves it unset on macOS" {
  stub_uname "$BATS_TEST_TMPDIR/uname-bin"
  local os
  for os in Linux Darwin; do
    STUB_UNAME=$os PATH="$BATS_TEST_TMPDIR/uname-bin:$PATH" run bash -c 'unset QMD_REMOTE_URL; . "$1"; echo "${QMD_REMOTE_URL:-unset}"' _ "$CONFIG_DIR/qmd.sh"
    [ "$status" -eq 0 ]
    if [ "$os" = Linux ]; then
      [ "$output" = "http://127.0.0.1:7832" ]
    else
      [ "$output" = "unset" ]
    fi
  done
}

@test "sourcing profile sets QMD_LOW_VRAM on Linux only" {
  [ -L "$HOME/.profile" ] || skip "dotfiles not deployed (~/.profile not a symlink)"
  run bash -c 'unset QMD_LOW_VRAM; . "$HOME/.profile" >/dev/null 2>&1; echo "${QMD_LOW_VRAM:-unset}"'
  [ "$status" -eq 0 ]
  if [ "$(uname)" = "Linux" ]; then
    [ "$output" = "1" ]
  else
    [ "$output" = "unset" ]
  fi
}

# ---------------------------------------------------------------------------
# Headless Obsidian: the Xvfb display stays out of the login environment
# ---------------------------------------------------------------------------
# OBSIDIAN_VAULT_PATH is the positive control: it proves the headless-Obsidian
# block ran, so the two display assertions cannot pass on a skipped branch.

@test "sourcing profile on a headless Obsidian host exports neither DISPLAY nor XAUTHORITY" {
  require_linux "the headless Obsidian block"
  local home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$home/.config/obsidian"
  : >"$home/.config/obsidian/Xauthority"
  run env HOME="$home" bash -c \
    'unset DISPLAY XAUTHORITY OBSIDIAN_VAULT_PATH; . "$1" >/dev/null 2>&1
     printf "%s\n" "${OBSIDIAN_VAULT_PATH-unset}" "DISPLAY=${DISPLAY-unset}" "XAUTHORITY=${XAUTHORITY-unset}"' \
    _ "$STOW_DIR/shell/dot-profile"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$home/box/TX-AI/streams-control" ]
  [ "${lines[1]}" = "DISPLAY=unset" ]
  [ "${lines[2]}" = "XAUTHORITY=unset" ]
}

# ---------------------------------------------------------------------------
# Non-interactive environment (functional test)
# ---------------------------------------------------------------------------

@test "non-interactive zsh has DOTFILES_SHELL_DIR set" {
  [ -L "$HOME/.zshenv" ] || skip "dotfiles not deployed (~/.zshenv not a symlink)"
  run zsh -c 'source "$HOME/.zshenv" 2>/dev/null; echo "DIR=${DOTFILES_SHELL_DIR:+SET}"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"DIR=SET"* ]]
}

@test "non-interactive bash has DOTFILES_SHELL_DIR set" {
  [ -L "$HOME/.bashrc" ] || skip "dotfiles not deployed (~/.bashrc not a symlink)"
  run bash -c 'source "$HOME/.bashrc" 2>/dev/null; echo "DIR=${DOTFILES_SHELL_DIR:+SET}"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"DIR=SET"* ]]
}

# Startup latency budgets live in tests/perf/shell-startup-perf.bats, outside
# this directory's glob, so they are measured on a quiet machine rather than at
# the tail of the full suite.

# Whether an alias defined in the `.profile` chain resolves depends on the
# invocation, not the shell: bash leaves `expand_aliases` off so a `bash -lc`
# caller never sees one, while POSIX mode turns it on so a `sh -lc` caller on
# macOS does. A function behaves identically in every shape. AGENTS.md states
# the rule; these pin it, because the failure is a command that silently does
# not exist for exactly the scripted callers these files configure.
@test "dot-profile defines no aliases" {
  run ! grep -qE '^[[:space:]]*alias[[:space:]]' "$STOW_DIR/shell/dot-profile"
}

@test "no config/shell fragment defines an alias" {
  # The fragments are sourced by the same loop, so the rule is the file set's,
  # not any one file's. shell-functions is excluded: the rc files source it
  # behind their interactive guards, where aliases are supported.
  run ! grep -rqE '^[[:space:]]*alias[[:space:]]' --include='*.sh' "$CONFIG_DIR"
}

@test "a fragment-defined function resolves under bash -lc, where an alias would not" {
  [ -L "$HOME/.profile" ] || skip "dotfiles not deployed (~/.profile not a symlink)"
  command -v xr >/dev/null 2>&1 || skip "xurl-rs (xr) not installed"
  # The property the two assertions above exist to protect, checked in the shape
  # that discriminates: bash leaves `expand_aliases` off, so the same name
  # defined as an alias reports "command not found" here. Scoped to `bash -lc`
  # rather than every shape because the sourcing loop is gated on
  # BASH_VERSION/ZSH_VERSION, so a dash `sh -lc` caller never reads the
  # fragments at all and defines neither form.
  run bash -lc 'typeset -f xurl >/dev/null && echo DEFINED'
  [ "$status" -eq 0 ]
  [ "$output" = "DEFINED" ]
}

# ---------------------------------------------------------------------------
# gnu-time.sh
# ---------------------------------------------------------------------------

# A stand-in Homebrew prefix whose bin/time echoes its arguments. The fragment
# reads HOMEBREW_PREFIX, so the tests point that at the stub and leave PATH to
# the host; a host with its own gtime binary skips the cases that need none.
_stub_brew_time() {
  mkdir -p "$BATS_TEST_TMPDIR/brew/bin"
  printf '#!/bin/sh\necho "gnu-time $*"\n' > "$BATS_TEST_TMPDIR/brew/bin/time"
  chmod +x "$BATS_TEST_TMPDIR/brew/bin/time"
}

_skip_if_host_gtime() {
  if command -v gtime >/dev/null 2>&1; then skip "this host has a gtime binary"; fi
}

@test "gnu-time.sh: gtime runs Homebrew's time with its arguments under bash" {
  _skip_if_host_gtime
  _stub_brew_time
  run env HOMEBREW_PREFIX="$BATS_TEST_TMPDIR/brew" bash -c ". '$CONFIG_DIR/gnu-time.sh'; gtime -f '%M' true"
  [ "$status" -eq 0 ]
  [ "$output" = "gnu-time -f %M true" ]
}

@test "gnu-time.sh: gtime runs Homebrew's time with its arguments under zsh" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  _skip_if_host_gtime
  _stub_brew_time
  run env HOMEBREW_PREFIX="$BATS_TEST_TMPDIR/brew" zsh -fc ". '$CONFIG_DIR/gnu-time.sh'; gtime -v true"
  [ "$status" -eq 0 ]
  [ "$output" = "gnu-time -v true" ]
}

@test "gnu-time.sh: a gtime binary on PATH is left to answer" {
  _stub_brew_time
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho binary\n' > "$BATS_TEST_TMPDIR/bin/gtime"
  chmod +x "$BATS_TEST_TMPDIR/bin/gtime"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" HOMEBREW_PREFIX="$BATS_TEST_TMPDIR/brew" \
    bash -c ". '$CONFIG_DIR/gnu-time.sh'; type -t gtime; gtime"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'file\nbinary')" ]
}

@test "gnu-time.sh: nothing is defined without GNU time" {
  _skip_if_host_gtime
  run env HOMEBREW_PREFIX="$BATS_TEST_TMPDIR/none" bash -c ". '$CONFIG_DIR/gnu-time.sh'; type -t gtime"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}
