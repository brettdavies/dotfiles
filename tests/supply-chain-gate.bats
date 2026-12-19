#!/usr/bin/env bats
# Verifies the supply-chain age gate configured in config/shell/supply-chain.sh.
#
# For each supported package manager that's installed on the host, this file:
#   1. Asserts the installed PM version supports the cooldown feature. On a
#      deployed dotfiles host (~/.profile is a symlink) a too-old version is
#      a hard failure with a remediation hint; off-host (fresh CI checkout)
#      it's a precondition skip — see
#      docs/solutions/conventions/bats-precondition-skips-for-deploy-dependent-tests-2026-05-15.md
#   2. Asserts the expected env var (or, for Bundler, the global config file)
#      is produced when `config/shell/supply-chain.sh` is sourced.
#   3. Probes the gate with a currently-installed dependency whose upstream
#      latest is within the cooldown window. Skips when no eligible candidate
#      exists (we never install a new tool just to test the gate).
#
# pnpm and yarn aren't installed on every host; those tests skip cleanly.
# pip's live-probe is omitted because the project's Claude Code policy denies
# `pip:*` invocations; the env-var assertion still runs.
#
# Run: bats tests/supply-chain-gate.bats
# run-tests: parallel

REPO_ROOT="$BATS_TEST_DIRNAME/.."
SUPPLY_CHAIN_SH="$REPO_ROOT/config/shell/supply-chain.sh"
COOLDOWN_DAYS=3
MAX_CANDIDATE_PROBES=20

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------

# Echo ISO-8601 cutoff timestamp (now - COOLDOWN_DAYS).
_cutoff_iso() {
  case "$(uname -s)" in
    Darwin) date -u -v-"${COOLDOWN_DAYS}"d +%Y-%m-%dT%H:%M:%SZ ;;
    *) date -u -d "${COOLDOWN_DAYS} days ago" +%Y-%m-%dT%H:%M:%SZ ;;
  esac
}

# Echo 1 if version $1 >= version $2 under `sort -V`, else 0.
_ver_ge() {
  local lowest
  lowest=$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)
  [ "$lowest" = "$2" ] && echo 1 || echo 0
}

# Source supply-chain.sh in a clean bash subshell, echo the value of var $1.
_sourced_var() {
  bash -c "source '$SUPPLY_CHAIN_SH' >/dev/null 2>&1; printf '%s' \"\$${1}\""
}

# Echo npm_config_min_release_age as supply-chain.sh sets it when a fake npm
# prefix leads PATH. $1 is the body of that prefix's package.json (no file when
# empty); $2 is what its `npm --version` prints, and running it leaves
# $BATS_TEST_TMPDIR/npm-ran behind. The variable is dropped from the environment
# first, so a value inherited from a deployed shell cannot stand in for the one
# the script sets.
_age_with_fake_npm() {
  local prefix="$BATS_TEST_TMPDIR/prefix"
  mkdir -p "$prefix/bin"
  printf '#!/bin/sh\n: >"%s/npm-ran"\necho "%s"\n' "$BATS_TEST_TMPDIR" "$2" >"$prefix/bin/npm"
  chmod +x "$prefix/bin/npm"
  if [ -n "$1" ]; then
    mkdir -p "$prefix/lib/node_modules/npm"
    printf '%s\n' "$1" >"$prefix/lib/node_modules/npm/package.json"
  fi
  env -u npm_config_min_release_age PATH="$prefix/bin:$PATH" \
    bash -c "source '$SUPPLY_CHAIN_SH' >/dev/null 2>&1; printf '%s' \"\$npm_config_min_release_age\""
}

# Run a command with supply-chain.sh's settings exported, so a gate probe checks
# the shipped config on any host, deployed or not.
_with_gate() {
  bash -c 'source "$1" >/dev/null 2>&1; shift; exec "$@"' _ "$SUPPLY_CHAIN_SH" "$@"
}

# Echo upstream latest version + upload time for a pypi package as "ver|time".
# Empty on lookup failure. Always exits 0 so callers using $(...) don't trip
# `set -e` (bats sets `inherit_errexit`).
_pypi_latest() {
  local pkg="$1" info
  info=$(curl -fsS --max-time 10 "https://pypi.org/pypi/$pkg/json" 2>/dev/null) || return 0
  [ -z "$info" ] && return 0
  printf '%s' "$info" | jaq -r '.info.version as $v | "\($v)|\(.releases[$v][0].upload_time // "")"' 2>/dev/null || true
}

# Assert $name version $actual is at least $required. On a deployed dotfiles
# host (~/.profile symlink), fail loudly with $upgrade_hint; otherwise treat
# the version gap as a precondition skip — generic CI runners aren't the
# user's machine and aren't subject to the cooldown-version policy.
_require_version() {
  local actual="$1" required="$2" name="$3" upgrade_hint="$4"
  [ "$(_ver_ge "$actual" "$required")" -eq 1 ] && return 0
  [ -L "$HOME/.profile" ] || skip "$name $actual < $required (host not deployed; cooldown-version policy n/a)"
  echo "$name $actual does not support the cooldown feature (needs >= $required). $upgrade_hint"
  return 1
}

# ----------------------------------------------------------------------------
# uv
# ----------------------------------------------------------------------------

@test "uv: installed version supports UV_EXCLUDE_NEWER (>= 0.9.17)" {
  command -v uv >/dev/null 2>&1 || skip "uv not installed"
  _require_version "$(uv --version 2>/dev/null | awk '{print $2}')" "0.9.17" "uv" "brew upgrade uv"
}

@test "uv: supply-chain.sh exports UV_EXCLUDE_NEWER='3 days'" {
  command -v uv >/dev/null 2>&1 || skip "uv not installed"
  _require_version "$(uv --version 2>/dev/null | awk '{print $2}')" "0.9.17" "uv" "brew upgrade uv"
  local v
  v=$(_sourced_var UV_EXCLUDE_NEWER)
  [ "$v" = "${COOLDOWN_DAYS} days" ] || {
    echo "got: $v"
    return 1
  }
}

@test "uv: gate holds an in-window upstream release back on an installed tool" {
  command -v uv >/dev/null 2>&1 || skip "uv not installed"
  command -v curl >/dev/null 2>&1 || skip "curl not available"
  command -v jaq >/dev/null 2>&1 || skip "jaq not available"
  _require_version "$(uv --version 2>/dev/null | awk '{print $2}')" "0.9.17" "uv" "brew upgrade uv"

  local cutoff tools tool info ver upload candidate latest probed=0
  cutoff=$(_cutoff_iso)
  tools=$(uv tool list 2>/dev/null | awk '/^[A-Za-z0-9]/ {print $1}')
  [ -n "$tools" ] || skip "no uv tools installed; no candidates to probe"

  for tool in $tools; do
    probed=$((probed + 1))
    [ "$probed" -gt "$MAX_CANDIDATE_PROBES" ] && break
    info=$(_pypi_latest "$tool")
    [ -z "$info" ] && continue
    ver=${info%%|*}
    upload=${info##*|}
    [ -z "$upload" ] && continue
    if [ "$upload" \> "$cutoff" ]; then
      candidate="$tool"
      latest="$ver"
      break
    fi
  done

  [ -n "${candidate:-}" ] || skip "no uv tool has an upstream release inside the ${COOLDOWN_DAYS}-day window"
  echo "# uv candidate: $candidate latest=$latest cutoff=$cutoff" >&3

  local tmpdir resolved
  tmpdir=$(mktemp -d "$BATS_TEST_TMPDIR/gate-uv-XXXXXX")
  uv venv --quiet --seed "$tmpdir/.venv" >/dev/null 2>&1 \
    || {
      echo "uv venv setup failed"
      return 1
    }
  resolved=$(_with_gate uv pip install --python "$tmpdir/.venv/bin/python" --dry-run "$candidate" 2>&1 \
    | awk -v p="$candidate" '$0 ~ "^ \\+ "p"==" {sub("^ \\+ "p"==", ""); sub("[[:space:]].*$", ""); print; exit}')

  [ -n "$resolved" ] || {
    echo "could not parse resolved version for $candidate"
    return 1
  }
  echo "# uv resolved: $candidate==$resolved (held back from $latest)" >&3
  [ "$resolved" != "$latest" ] \
    || {
      echo "uv gate ineffective: $candidate resolved to latest $latest"
      return 1
    }
}

# ----------------------------------------------------------------------------
# npm
# ----------------------------------------------------------------------------

@test "npm: installed version supports min-release-age (>= 11.10.0)" {
  command -v npm >/dev/null 2>&1 || skip "npm not installed"
  _require_version "$(npm --version 2>/dev/null)" "11.10.0" "npm" "brew upgrade node"
}

@test "npm: supply-chain.sh exports npm_config_min_release_age=3" {
  command -v npm >/dev/null 2>&1 || skip "npm not installed"
  _require_version "$(npm --version 2>/dev/null)" "11.10.0" "npm" "brew upgrade node"
  local v
  v=$(_sourced_var npm_config_min_release_age)
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}

@test "npm: the version comes from the layout's package.json, without starting npm" {
  local v
  v=$(_age_with_fake_npm $'{\n  "name": "npm",\n  "version": "11.10.0",\n  "description": "d"\n}' "10.0.0")
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
  [ ! -e "$BATS_TEST_TMPDIR/npm-ran" ] || {
    echo "npm was started"
    return 1
  }
}

@test "npm: a layout with no package.json falls back to npm --version" {
  local v
  v=$(_age_with_fake_npm "" "11.10.0")
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}

@test "npm: a package.json with no version line falls back to npm --version" {
  local v
  v=$(_age_with_fake_npm '{"name":"npm","version":"10.0.0"}' "11.10.0")
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}

# The probe installs the npm package itself: it bundles every dependency, so
# the dry run has nothing else to resolve and takes about 1 s, where a global
# with a large dependency tree can run past the per-test time limit on a loaded
# host.
@test "npm: gate holds an in-window release of the npm package back" {
  command -v npm >/dev/null 2>&1 || skip "npm not installed"
  _require_version "$(npm --version 2>/dev/null)" "11.10.0" "npm" "brew upgrade node"

  local cutoff latest published
  cutoff=$(_cutoff_iso)
  latest=$(npm view npm version 2>/dev/null || true)
  [ -n "$latest" ] || skip "could not read the npm package's latest version from the registry"
  # time.modified bumps on any metadata change (deprecations, dist-tag edits),
  # not just a publish, so read the latest version's own publish time, as the
  # uv probe does.
  published=$(npm view npm time --json 2>/dev/null \
    | jaq -r --arg v "$latest" '.[$v] // ""' 2>/dev/null || true)
  [ -n "$published" ] || skip "could not read the publish time of npm $latest from the registry"
  [ "$published" \> "$cutoff" ] \
    || skip "npm's latest release ($latest, published $published) is older than the ${COOLDOWN_DAYS}-day window"
  echo "# npm latest=$latest published=$published cutoff=$cutoff" >&3

  local tmpdir resolved
  tmpdir=$(mktemp -d "$BATS_TEST_TMPDIR/gate-npm-XXXXXX")
  (
    cd "$tmpdir" || exit 1
    printf '{"name":"gate-test","version":"0.0.0","private":true}\n' >package.json
    _with_gate npm install --dry-run --no-audit --no-fund npm 2>&1
  ) | awk '$1 == "add" && $2 == "npm" {print $3; exit}' >"$tmpdir/resolved.txt"
  resolved=$(cat "$tmpdir/resolved.txt" 2>/dev/null || true)

  [ -n "$resolved" ] || {
    echo "could not parse the resolved version of npm"
    return 1
  }
  echo "# npm resolved: npm@$resolved (held back from $latest)" >&3
  [ "$resolved" != "$latest" ] \
    || {
      echo "npm gate ineffective: npm resolved to latest $latest"
      return 1
    }
}

# ----------------------------------------------------------------------------
# pnpm (skip if not installed)
# ----------------------------------------------------------------------------

@test "pnpm: installed version supports minimum-release-age (>= 10.16.0)" {
  command -v pnpm >/dev/null 2>&1 || skip "pnpm not installed"
  _require_version "$(pnpm --version 2>/dev/null)" "10.16.0" "pnpm" "Upgrade pnpm: bun add -g pnpm@latest"
}

@test "pnpm: supply-chain.sh exports npm_config_minimum_release_age in minutes" {
  command -v pnpm >/dev/null 2>&1 || skip "pnpm not installed"
  _require_version "$(pnpm --version 2>/dev/null)" "10.16.0" "pnpm" "Upgrade pnpm: bun add -g pnpm@latest"
  local v expected
  v=$(_sourced_var npm_config_minimum_release_age)
  expected=$((COOLDOWN_DAYS * 24 * 60))
  [ "$v" = "$expected" ] || {
    echo "got: $v, expected: $expected"
    return 1
  }
}

# ----------------------------------------------------------------------------
# yarn (skip if not installed)
# ----------------------------------------------------------------------------

@test "yarn: installed version supports npmMinimalAgeGate (>= 4.6.0)" {
  command -v yarn >/dev/null 2>&1 || skip "yarn not installed"
  _require_version "$(yarn --version 2>/dev/null)" "4.6.0" "yarn" "Upgrade yarn: corepack prepare yarn@stable --activate"
}

@test "yarn: supply-chain.sh exports YARN_NPM_MINIMAL_AGE_GATE as hours" {
  command -v yarn >/dev/null 2>&1 || skip "yarn not installed"
  _require_version "$(yarn --version 2>/dev/null)" "4.6.0" "yarn" "Upgrade yarn: corepack prepare yarn@stable --activate"
  local v expected
  v=$(_sourced_var YARN_NPM_MINIMAL_AGE_GATE)
  expected="$((COOLDOWN_DAYS * 24))h"
  [ "$v" = "$expected" ] || {
    echo "got: $v, expected: $expected"
    return 1
  }
}

# ----------------------------------------------------------------------------
# pip
# ----------------------------------------------------------------------------

@test "pip: installed version supports PIP_UPLOADED_PRIOR_TO (>= 26.0)" {
  local pip_cmd=""
  for c in pip3 pip; do
    if command -v "$c" >/dev/null 2>&1; then
      pip_cmd="$c"
      break
    fi
  done
  [ -n "$pip_cmd" ] || skip "pip not installed"
  _require_version "$("$pip_cmd" --version 2>/dev/null | awk '{print $2}')" "26.0" "$pip_cmd" "Upgrade pip: $pip_cmd install --upgrade pip"
}

@test "pip: supply-chain.sh exports PIP_UPLOADED_PRIOR_TO as ISO-8601 cutoff" {
  command -v date >/dev/null 2>&1 || skip "date not available"
  local v
  v=$(_sourced_var PIP_UPLOADED_PRIOR_TO)
  [[ "$v" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
    || {
      echo "PIP_UPLOADED_PRIOR_TO=$v is not a valid ISO-8601 UTC timestamp"
      return 1
    }
}

# ----------------------------------------------------------------------------
# Bundler
# ----------------------------------------------------------------------------

@test "bundler: installed version supports cooldown (>= 4.0.13)" {
  command -v bundle >/dev/null 2>&1 || skip "bundler not installed"
  _require_version "$(bundle --version 2>/dev/null | awk '{print $NF}')" "4.0.13" "Bundler" "gem update --system && gem install bundler -v '>= 4.0.13'"
}

@test "bundler: supply-chain.sh exports BUNDLE_COOLDOWN=3" {
  command -v bundle >/dev/null 2>&1 || skip "bundler not installed"
  _require_version "$(bundle --version 2>/dev/null | awk '{print $NF}')" "4.0.13" "Bundler" "gem update --system && gem install bundler -v '>= 4.0.13'"
  local v
  v=$(_sourced_var BUNDLE_COOLDOWN)
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}

@test "bundler: global config (~/.bundle/config) carries cooldown=3" {
  command -v bundle >/dev/null 2>&1 || skip "bundler not installed"
  _require_version "$(bundle --version 2>/dev/null | awk '{print $NF}')" "4.0.13" "Bundler" "gem update --system && gem install bundler -v '>= 4.0.13'"
  # Trigger the writer if it hasn't run yet in this process.
  bash -c "source '$SUPPLY_CHAIN_SH' >/dev/null 2>&1" >/dev/null 2>&1 || true
  local cfg="${BUNDLE_USER_CONFIG:-${HOME}/.bundle/config}"
  [ -f "$cfg" ] || {
    echo "expected $cfg to exist"
    return 1
  }
  grep -Eq "^BUNDLE_COOLDOWN:[[:space:]]+[\"']?${COOLDOWN_DAYS}[\"']?[[:space:]]*$" "$cfg" \
    || {
      echo "expected BUNDLE_COOLDOWN=\"${COOLDOWN_DAYS}\" in $cfg; actual:"
      cat "$cfg"
      return 1
    }
}

# ----------------------------------------------------------------------------
# bun
# ----------------------------------------------------------------------------

# Bun reads no environment variable for its cooldown, so stow/bun/dot-bunfig.toml
# repeats the window as a literal in seconds and must keep step with the others.
@test "bun: bunfig.toml's minimumReleaseAge is the same cooldown, in seconds" {
  local v
  v=$(sed -n 's/^minimumReleaseAge = \([0-9][0-9]*\)$/\1/p' "$REPO_ROOT/stow/bun/dot-bunfig.toml")
  [ "$v" = "$((COOLDOWN_DAYS * 86400))" ] || {
    echo "got: ${v:-no minimumReleaseAge line}"
    return 1
  }
}

# ----------------------------------------------------------------------------
# Homebrew
# ----------------------------------------------------------------------------

# Homebrew has no release-age setting; `bu` holds back a third-party tap's
# formula younger than this, and scripts/upgrade/brew.sh refuses to run without it.
@test "brew: supply-chain.sh exports BREW_TAP_COOLDOWN_DAYS=3" {
  local v
  v=$(_sourced_var BREW_TAP_COOLDOWN_DAYS)
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}

# The yazi pin bump takes an upstream commit only once it has been on its branch
# this long, and refuses to move any pin without it.
@test "yazi pins: supply-chain.sh exports YAZI_PINS_COOLDOWN_DAYS=3" {
  local v
  v=$(_sourced_var YAZI_PINS_COOLDOWN_DAYS)
  [ "$v" = "$COOLDOWN_DAYS" ] || {
    echo "got: $v"
    return 1
  }
}
