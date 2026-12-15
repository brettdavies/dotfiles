#!/usr/bin/env bats
# PATH assembly across every shell invocation shape this repo supports.
#
# The supported set is the cross product of {zsh, bash} x {login, non-login} x
# {interactive, non-interactive}, plus the bare launchers that read no startup
# file at all. Which files each shape reads is documented in AGENTS.md "Shell
# Config Chain" and in the startup-file table in
# docs/solutions/deployment-issues/post-deployment-shell-config-fixes.md.
#
#   shape                            reads                              example
#   zsh   login     interactive      .zshenv .zprofile .zshrc .zlogin   terminal window, tmux pane, `ssh host`
#   zsh   login     non-interactive  .zshenv .zprofile .zlogin          `zsh -lc`
#   zsh   non-login interactive      .zshenv .zshrc                     `zsh -i`
#   zsh   non-login non-interactive  .zshenv                            `ssh host cmd`, cron with SHELL=zsh
#   bash  login     interactive      .bash_profile .profile .bashrc     login console, `bash -l`
#   bash  login     non-interactive  .bash_profile .profile             `bash -lc`
#   bash  non-login interactive      .bashrc .profile                   `bash -i`
#   bash  non-login non-interactive  nothing (or $BASH_ENV)             `bash script.sh`, git hooks, CI, agent Bash tool
#   dash  login     non-interactive  .profile                           `sh -lc` from a remote tool
#
# The dash row is the one that is easy to forget: /bin/sh is dash on Debian and
# Ubuntu, so any tool that reaches a machine with `sh -lc '<cmd>'` reads
# dot-profile under a shell with no arrays and no `[[`. A bash-only construct
# there is not a cosmetic warning — dash aborts the file, every PATH export
# below the fault never runs, and the caller cannot find the command it came
# for.
#
# Every shape is started from an `env -i` launchd-style environment, so a pass
# means the shape assembles PATH itself rather than inheriting it from a parent.
# That is the distinction that matters: a shell descended from a working shell
# looks correct no matter what its own startup files do.
#
# Run: bats tests/shell-path-matrix.bats
# run-tests: parallel

load lib/shell-canary

# `bats_test_function` generates the per-shape inherited-PATH tests below.
bats_require_minimum_version 1.11.0

BARE_PATH=/usr/bin:/bin:/usr/sbin:/sbin
# Every shape below runs with stdin from /dev/null. A non-login `bash -c` that
# sees itself as top-level (env -i clears SHLVL) reads ~/.bashrc when stdin is a
# socket, taking itself for an sshd session, and the Claude Code Bash tool can
# hand bats a socket.
REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
CONFIG_DIR="$REPO_ROOT/config/shell"

_skip_unless_deployed() {
  [ -L "$HOME/.profile" ] || skip "dotfiles not deployed (~/.profile not a symlink)"
}

# Run a script in one shape, under a launchd-style environment.
_shape() {
  local shell="$1" flags="$2" script="$3"
  env -i \
    HOME="$HOME" \
    USER="${USER:-$(id -un)}" \
    LOGNAME="${LOGNAME:-$(id -un)}" \
    TERM=xterm-256color \
    PATH="$BARE_PATH" \
    "$shell" "$flags" "$script" </dev/null
}

_path_in() {
  _shape "$1" "$2" 'printf "%s" "$PATH"'
}

# Position of an exact entry within a colon-separated PATH, or -1 when absent.
_index_of() {
  local path_str="$1" want="$2" i=0 entry
  local IFS=:
  for entry in $path_str; do
    [ "$entry" = "$want" ] && {
      printf '%s' "$i"
      return 0
    }
    i=$((i + 1))
  done
  printf '%s' "-1"
}

_assert_contains() {
  local label="$1" path_str="$2" entry="$3"
  [ "$(_index_of "$path_str" "$entry")" -ge 0 ] || {
    echo "$label: PATH is missing $entry"
    echo "PATH=$path_str"
    false
  }
}

# Everything dot-profile is responsible for putting on PATH, checked together so
# a failure names the specific missing entry rather than just "PATH looks wrong".
_assert_assembled_path() {
  local label="$1" path_str="$2"

  _assert_contains "$label" "$path_str" "$HOME/.local/bin"

  if [ -n "${HOMEBREW_PREFIX:-}" ] && [ -d "$HOMEBREW_PREFIX/bin" ]; then
    _assert_contains "$label" "$path_str" "$HOMEBREW_PREFIX/bin"
  fi
  [ -d "$HOME/.bun/bin" ] && _assert_contains "$label" "$path_str" "$HOME/.bun/bin"
  [ -d "$HOME/.cargo/bin" ] && _assert_contains "$label" "$path_str" "$HOME/.cargo/bin"

  # macOS only: /etc/zprofile runs path_helper, which prepends the system dirs
  # and demotes Homebrew. dot-zprofile repairs login shells and
  # config/shell/local-paths.sh repairs the rest, so Homebrew must win everywhere.
  if [ "$(uname -s)" = "Darwin" ] && [ -n "${HOMEBREW_PREFIX:-}" ]; then
    local hb usr
    hb=$(_index_of "$path_str" "$HOMEBREW_PREFIX/bin")
    usr=$(_index_of "$path_str" "/usr/bin")
    if [ "$usr" -ge 0 ]; then
      if [ "$hb" -lt 0 ] || [ "$hb" -ge "$usr" ]; then
        echo "$label: $HOMEBREW_PREFIX/bin (index $hb) must precede /usr/bin (index $usr)"
        echo "PATH=$path_str"
        false
      fi
    fi
  fi
}

# ---------------------------------------------------------------------------
# zsh
# ---------------------------------------------------------------------------

@test "zsh login interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "zsh -lic" "$(_path_in zsh -lic)"
}

@test "zsh login non-interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "zsh -lc" "$(_path_in zsh -lc)"
}

@test "zsh non-login interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "zsh -ic" "$(_path_in zsh -ic)"
}

@test "zsh non-login non-interactive assembles PATH" {
  _skip_unless_deployed
  # .zshenv is the only file this shape reads. It is the shape `ssh host cmd`
  # and a cron job with SHELL=zsh get, and the one that had zero environment
  # before .zshenv existed.
  _assert_assembled_path "zsh -c" "$(_path_in zsh -c)"
}

# ---------------------------------------------------------------------------
# bash
# ---------------------------------------------------------------------------

@test "bash login interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "bash -lic" "$(_path_in bash -lic)"
}

@test "bash login non-interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "bash -lc" "$(_path_in bash -lc)"
}

@test "bash non-login interactive assembles PATH" {
  _skip_unless_deployed
  _assert_assembled_path "bash -ic" "$(_path_in bash -ic)"
}

@test "bash non-login non-interactive reads no startup file" {
  _skip_unless_deployed
  # Not a gap: bash has no all-invocations file, so this shape inherits whatever
  # its launcher handed it. AGENTS.md requires scripts in this position to source
  # the helper they need. Pinning the contract keeps a future change from
  # quietly making scripts depend on an environment they do not get.
  run _shape bash -c 'printf "%s|%s" "$PATH" "${DOTFILES_SHELL_DIR:-UNSET}"'
  [ "$status" -eq 0 ]
  [ "$output" = "$BARE_PATH|UNSET" ] || {
    echo "expected the inherited bare PATH and no DOTFILES_SHELL_DIR"
    echo "got: $output"
    false
  }
}

# ---------------------------------------------------------------------------
# dash — /bin/sh on Debian and Ubuntu, and the shell remote tooling lands in
# ---------------------------------------------------------------------------

_skip_unless_dash() {
  command -v dash >/dev/null 2>&1 || skip "dash not installed"
}

@test "dash login non-interactive sources dot-profile without error" {
  _skip_unless_deployed
  _skip_unless_dash
  # Asserts on stderr rather than exit status: a shell reports the fault and
  # keeps going, so the status stays 0 while the rest of the file is skipped.
  # `${BASH_SOURCE[0]}` outside a BASH_VERSION guard fails exactly this way.
  run env -i HOME="$HOME" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}" \
    TERM=xterm-256color PATH="$BARE_PATH" \
    dash -lc 'true' </dev/null 2>&1
  [ -z "$output" ] || {
    echo "dash -lc reported startup errors; dot-profile is not POSIX-clean:"
    echo "$output"
    false
  }
}

@test "dash login non-interactive assembles PATH" {
  _skip_unless_deployed
  _skip_unless_dash
  # The non-fatal half of the same problem: dash treats `[[` as a command it
  # cannot find and takes the false branch, so a bash-only test silently
  # inverts and the block it guards never runs. Checking the assembled PATH
  # catches that, where checking stderr alone would not.
  _assert_assembled_path "dash -lc" "$(_path_in dash -lc)"
}

# ---------------------------------------------------------------------------
# Inherited ~/.local/bin: its wrappers must still shadow Homebrew
# ---------------------------------------------------------------------------
#
# A shell started under tmux or agent-slot inherits a PATH that already holds
# ~/.local/bin, and dot-profile's Homebrew block prepends itself ahead of the
# whole inherited PATH. ~/.local/bin holds wrappers that must shadow Homebrew
# binaries of the same name; the gh there carries the merge guard. A check that
# PATH merely contains ~/.local/bin passes with the order inverted.
#
# These shapes run under a scratch HOME whose startup files link to this
# checkout, so they test the files in the tree rather than the deployed
# ~/.profile, and a gh stub in its ~/.local/bin stands in for the wrapper.

PROFILE_SHAPES=("zsh -lic" "zsh -lc" "zsh -ic" "zsh -c" "bash -lic" "bash -lc" "bash -ic" "dash -lc")

# Writes the Homebrew prefix the shell ended with, its PATH, and where gh
# resolves, one per line. Startup files print to stdout under a scratch HOME
# (config/shell/gogcli.sh runs stow against $HOME/dotfiles), so the results go
# to a file instead.
REPORT='printf "%s\n%s\n%s\n" "${HOMEBREW_PREFIX-}" "$PATH" "$(command -v gh)" >"$MATRIX_OUT"'

_skip_unless_installed() {
  command -v "$1" >/dev/null 2>&1 || skip "$1 not installed"
}

_gh_stub() {
  mkdir -p "$1"
  printf '#!/bin/sh\n' >"$1/gh"
  chmod +x "$1/gh"
}

# Prints a HOME whose startup files are this checkout's, with a gh stub in
# ~/.local/bin.
_scratch_home() {
  local home="$BATS_TEST_TMPDIR/home" f
  mkdir -p "$home"
  ln -s "$REPO_ROOT/stow/shell/dot-profile" "$home/.profile"
  for f in zshenv zprofile zshrc; do
    ln -s "$REPO_ROOT/stow/zsh/dot-$f" "$home/.$f"
  done
  for f in bashrc bash_profile; do
    ln -s "$REPO_ROOT/stow/bash/dot-$f" "$home/.$f"
  done
  _gh_stub "$home/.local/bin"
  printf '%s' "$home"
}

# Runs a script in one shape from env -i under HOME and an inherited PATH.
# Arguments after the script are extra VAR=value entries for the environment.
_inherited_shape() {
  local home="$1" path_str="$2" shell="$3" flags="$4" script="$5"
  shift 5
  env -i \
    HOME="$home" \
    USER="${USER:-$(id -un)}" \
    LOGNAME="${LOGNAME:-$(id -un)}" \
    TERM=xterm-256color \
    PATH="$path_str" \
    MATRIX_OUT="$BATS_TEST_TMPDIR/out" \
    "$@" \
    "$shell" "$flags" "$script" </dev/null >"$BATS_TEST_TMPDIR/startup.log" 2>&1
}

_report_line() {
  [ -f "$BATS_TEST_TMPDIR/out" ] || {
    echo "the shell wrote no report; its output:"
    cat "$BATS_TEST_TMPDIR/startup.log"
    return 1
  }
  sed -n "${1}p" "$BATS_TEST_TMPDIR/out"
}

_assert_gh_is_local_stub() {
  local label="$1" home="$2" gh
  gh=$(_report_line 3) || return 1
  [ "$gh" = "$home/.local/bin/gh" ] || {
    echo "$label: gh resolved to '$gh', not the stub in ~/.local/bin"
    echo "PATH=$(_report_line 2)"
    false
  }
}

# The tmux-inherited shape. agent-slot pins this PATH and starts each slot
# session from it with no HOMEBREW_PREFIX, so dot-profile detects the host's
# Homebrew itself and prepends it.
_assert_inherited_local_bin_leads_homebrew() {
  local shell="$1" flags="$2" home prefix path_str lb hb
  _skip_unless_installed "$shell"
  home=$(_scratch_home)
  _inherited_shape "$home" \
    "$home/.local/bin:/home/linuxbrew/.linuxbrew/bin:/opt/homebrew/bin:/usr/local/bin:$BARE_PATH" \
    "$shell" "$flags" "$REPORT"
  prefix=$(_report_line 1) || return 1
  [ -n "$prefix" ] || skip "no Homebrew on this host"
  path_str=$(_report_line 2)
  lb=$(_index_of "$path_str" "$home/.local/bin")
  hb=$(_index_of "$path_str" "$prefix/bin")
  [ "$lb" -ge 0 ] && [ "$hb" -ge 0 ] && [ "$lb" -lt "$hb" ] || {
    echo "$shell $flags: ~/.local/bin (index $lb) must precede $prefix/bin (index $hb)"
    echo "PATH=$path_str"
    false
  }
  _assert_gh_is_local_stub "$shell $flags" "$home"
}

# A shell started from one that already holds Homebrew ahead of ~/.local/bin
# with HOMEBREW_PREFIX exported, so dot-profile skips its Homebrew block. A
# nested login shell in a slot, and the shell that takes Claude Code's PATH
# snapshot, start this way.
_assert_local_gh_beats_inherited_homebrew() {
  local shell="$1" flags="$2" home brew="$BATS_TEST_TMPDIR/brew"
  _skip_unless_installed "$shell"
  home=$(_scratch_home)
  _gh_stub "$brew/bin"
  mkdir -p "$brew/sbin"
  _inherited_shape "$home" "$brew/bin:$brew/sbin:$home/.local/bin:$BARE_PATH" \
    "$shell" "$flags" "$REPORT" HOMEBREW_PREFIX="$brew"
  _assert_gh_is_local_stub "$shell $flags" "$home"
}

for _shape in "${PROFILE_SHAPES[@]}"; do
  # Deliberate word split: "zsh -lic" becomes zsh and -lic.
  # shellcheck disable=SC2086
  bats_test_function --description "$_shape keeps an inherited ~/.local/bin ahead of Homebrew" \
    -- _assert_inherited_local_bin_leads_homebrew $_shape
  # shellcheck disable=SC2086
  bats_test_function --description "$_shape resolves gh from ~/.local/bin over an inherited Homebrew prefix" \
    -- _assert_local_gh_beats_inherited_homebrew $_shape
done
unset _shape

# ---------------------------------------------------------------------------
# Every shape that reads a startup file must also get the shell config chain
# ---------------------------------------------------------------------------

@test "every startup-file-reading shape exports DOTFILES_SHELL_DIR" {
  _skip_unless_deployed
  local failures=""
  for shape in "zsh -lic" "zsh -lc" "zsh -ic" "zsh -c" \
    "bash -lic" "bash -lc" "bash -ic"; do
    # Deliberate word split: "zsh -lic" becomes $1=zsh $2=-lic.
    # shellcheck disable=SC2086
    set -- $shape
    out=$(_shape "$1" "$2" 'printf "%s" "${DOTFILES_SHELL_DIR:-UNSET}"')
    [ "$out" = "UNSET" ] && failures="$failures [$shape]"
  done
  [ -z "$failures" ] || {
    echo "shapes reached without the shell config chain:$failures"
    false
  }
}

@test "every startup-file-reading shape gets config/shell exports" {
  _skip_unless_deployed
  skip_unless_canary
  local failures=""
  for shape in "zsh -lic" "zsh -lc" "zsh -ic" "zsh -c" \
    "bash -lic" "bash -lc" "bash -ic"; do
    # Deliberate word split: "zsh -lic" becomes $1=zsh $2=-lic.
    # shellcheck disable=SC2086
    set -- $shape
    out=$(_shape "$1" "$2" 'printf "%s" "${UV_MALWARE_CHECK:-UNSET}"')
    [ "$out" = "UNSET" ] && failures="$failures [$shape]"
  done
  [ -z "$failures" ] || {
    echo "shapes missing config/shell exports:$failures"
    false
  }
}

# ---------------------------------------------------------------------------
# Bare launchers
# ---------------------------------------------------------------------------

@test "cron-shape zsh assembles PATH" {
  _skip_unless_deployed
  # cron runs a non-login, non-interactive shell with a minimal PATH. With zsh
  # as SHELL, .zshenv carries the environment.
  _assert_assembled_path "cron zsh" "$(_path_in zsh -c)"
}

@test "agent Bash tool shape promotes keg-only Ruby via BASH_ENV wiring" {
  _skip_unless_deployed
  load lib/platform
  require_macos "keg-only Ruby demotion is Apple-specific"
  bp="${HOMEBREW_PREFIX:-$(brew --prefix 2>/dev/null)}"
  [ -n "$bp" ] && [ -d "$bp/opt/ruby/bin" ] || skip "keg-only Homebrew Ruby not installed"

  # Non-login non-interactive bash reads no startup file, so Claude Code's Bash
  # tool is wired through CLAUDE_ENV_FILE by
  # stow/claude/dot-claude/bash-env-path.sh. That wiring sources local-paths.sh
  # to fix the order of a few directories; the one checked here is keg-only
  # Ruby ahead of /usr/bin, so `bundle` does not resolve to macOS system
  # Bundler 1.x, below the cooldown floor.
  #
  # It deliberately does not assemble PATH. The Bash tool is expected to inherit
  # a populated PATH from whatever launched Claude Code, and this wiring only
  # repairs an ordering problem inheritance cannot fix. The generator's own
  # behavior is covered by tests/claude-bash-env-path.bats.
  local hook="$BATS_TEST_DIRNAME/../stow/claude/dot-claude/bash-env-path.sh"
  local env_file
  env_file="$(mktemp)"
  CLAUDE_ENV_FILE="$env_file" bash "$hook"

  # Reproduce the demoted order: ruby present but behind /usr/bin.
  run env -i HOME="$HOME" PATH="/usr/bin:/bin:$bp/opt/ruby/bin" \
    bash -c "source '$env_file'; command -v bundle" </dev/null
  rm -f "$env_file"

  [ "$status" -eq 0 ]
  [[ "$output" == "$bp"/* ]] || {
    echo "bundle resolved to '$output' (expected under $bp)"
    false
  }
}

# The agent Bash tool restores the PATH its shell snapshot captured when the
# session started, then sources config/shell/local-paths.sh before each command.
# A snapshot taken in a shell that held Homebrew ahead of ~/.local/bin keeps
# that order for the whole session unless local-paths.sh moves it back.
_assert_local_paths_restores_local_bin() {
  local shell="$1" flags="$2" home brew="$BATS_TEST_TMPDIR/brew"
  _skip_unless_installed "$shell"
  home=$(_scratch_home)
  _gh_stub "$brew/bin"
  _inherited_shape "$home" "$brew/bin:$home/.local/bin:$BARE_PATH" "$shell" "$flags" \
    ". \"\$MATRIX_CONFIG_DIR/local-paths.sh\"; $REPORT" \
    HOMEBREW_PREFIX="$brew" MATRIX_CONFIG_DIR="$CONFIG_DIR"
  _assert_gh_is_local_stub "local-paths.sh under $shell" "$home"
}

bats_test_function --description "agent Bash tool shape: local-paths.sh puts ~/.local/bin back ahead of Homebrew under bash" \
  -- _assert_local_paths_restores_local_bin bash -c
bats_test_function --description "agent Bash tool shape: local-paths.sh puts ~/.local/bin back ahead of Homebrew under zsh" \
  -- _assert_local_paths_restores_local_bin zsh -fc

# ---------------------------------------------------------------------------
# A caller-set OP_SERVICE_ACCOUNT_TOKEN survives startup
# ---------------------------------------------------------------------------
#
# ~/.secrets exports the token unconditionally, so a launcher that hands a
# headless process a dummy or empty value would get the real one back from the
# first shell that reads dot-profile. dot-profile keeps a value the caller set,
# empty included, and loads the file's value only when the caller set none.
#
# The sandbox ~/.secrets holds fake values, and the child reports a label, never
# a value, so a miswired test cannot print a real token.

OP_TOKEN_SHAPES=("zsh -c" "bash -lc" "sh -lc")
OP_TOKEN_DUMMY=review-sandbox-no-token
OP_TOKEN_FROM_FILE=fake-token-from-sandbox-secrets

# A child of the shell under test, so a variable the shell did not export reads
# as unset.
_write_op_token_reporter() {
  cat >"$1" <<'REPORTER'
#!/bin/sh
if [ -z "${OP_SERVICE_ACCOUNT_TOKEN+x}" ]; then label=unset
elif [ -z "$OP_SERVICE_ACCOUNT_TOKEN" ]; then label=empty
elif [ "$OP_SERVICE_ACCOUNT_TOKEN" = "$WANT_DUMMY" ]; then label=dummy
elif [ "$OP_SERVICE_ACCOUNT_TOKEN" = "$WANT_FROM_FILE" ]; then label=from-file
else label=other
fi
printf '%s %s\n' "$label" "${OP_TEST_OTHER_SECRET:+other-loaded}" >"$MATRIX_OUT"
REPORTER
  chmod +x "$1"
}

# <shell> <flags> <caller's value: dummy, empty, or unset> <label the child sees>
_assert_op_token_startup() {
  local shell="$1" flags="$2" given="$3" want="$4" home got
  local -a caller=()
  _skip_unless_installed "$shell"
  home=$(_scratch_home)
  printf 'export OP_SERVICE_ACCOUNT_TOKEN=%s\nexport OP_TEST_OTHER_SECRET=x\n' "$OP_TOKEN_FROM_FILE" >"$home/.secrets"
  _write_op_token_reporter "$home/report-op-token"
  case "$given" in
    dummy) caller=(OP_SERVICE_ACCOUNT_TOKEN="$OP_TOKEN_DUMMY") ;;
    empty) caller=(OP_SERVICE_ACCOUNT_TOKEN=) ;;
  esac
  _inherited_shape "$home" "$BARE_PATH" "$shell" "$flags" '"$HOME/report-op-token"' \
    WANT_DUMMY="$OP_TOKEN_DUMMY" WANT_FROM_FILE="$OP_TOKEN_FROM_FILE" "${caller[@]}"
  got=$(_report_line 1) || return 1
  [ "$got" = "$want other-loaded" ] || {
    echo "$shell $flags, caller value $given: the child saw '$got', expected '$want other-loaded'"
    false
  }
}

for _shape in "${OP_TOKEN_SHAPES[@]}"; do
  # shellcheck disable=SC2086
  bats_test_function --description "$_shape keeps a dummy OP_SERVICE_ACCOUNT_TOKEN the caller set" \
    -- _assert_op_token_startup $_shape dummy dummy
  # shellcheck disable=SC2086
  bats_test_function --description "$_shape keeps an empty OP_SERVICE_ACCOUNT_TOKEN the caller set" \
    -- _assert_op_token_startup $_shape empty empty
  # shellcheck disable=SC2086
  bats_test_function --description "$_shape loads OP_SERVICE_ACCOUNT_TOKEN from ~/.secrets when the caller set none" \
    -- _assert_op_token_startup $_shape unset from-file
done
unset _shape
