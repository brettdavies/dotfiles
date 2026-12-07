# Shared setup for the browser-set suites (tests/playwright-*.bats): a sandbox
# cache, a fake platform and download tools, archives laid out the way
# Playwright launches from them, and the pinned playwright-core for the cases
# that run Playwright's own cleanup. Load with: load lib/browser-set

BS_ROOT="$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)"
BS_SCRIPT="$BS_ROOT/scripts/playwright-browsers-deploy.sh"
BS_PIN="$BS_ROOT/config/playwright/browsers.pin"
BS_CORE_CACHE="${BS_CORE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles-bats/playwright-core}"
BS_REAL_CURL="$(command -v curl)"

# Each archive and the executable Playwright launches from inside it, as read
# from the registry's EXECUTABLE_PATHS rather than from the scripts under test.
BS_ARCHIVE_SPECS=(
  chrome-linux64.zip=chrome-linux64/chrome
  chrome-headless-shell-linux64.zip=chrome-headless-shell-linux64/chrome-headless-shell
  webkit-ubuntu-24.04.zip=pw_run.sh
  webkit-ubuntu-26.04.zip=pw_run.sh
  ffmpeg-linux.zip=ffmpeg-linux
  'chrome-mac-arm64.zip=chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing'
  chrome-headless-shell-mac-arm64.zip=chrome-headless-shell-mac-arm64/chrome-headless-shell
  webkit-mac-15-arm64.zip=pw_run.sh
  ffmpeg-mac-arm64.zip=ffmpeg-mac
)

bs_sha256() {
  local out
  if command -v sha256sum >/dev/null 2>&1; then out=$(sha256sum "$1"); else out=$(shasum -a 256 "$1"); fi
  printf '%s\n' "${out%% *}"
}

# setup_file: BS_ARCHIVES (fixture archives), BS_TEST_PIN, the repo's pin with
# each archive's hash set to its fixture's, BS_OS_RELEASE, an Ubuntu 24.04
# os-release, and the uname and curl stubs bs_sandbox puts on PATH. The stubs
# are written once per file, not per test.
bs_build_archives() {
  local line name
  BS_ARCHIVES="$BATS_FILE_TMPDIR/archives"
  BS_TEST_PIN="$BATS_FILE_TMPDIR/test.pin"
  BS_OS_RELEASE="$BATS_FILE_TMPDIR/os-release"
  mkdir -p "$BS_ARCHIVES" "$BATS_FILE_TMPDIR/stubs"
  printf 'NAME="Ubuntu"\nVERSION_ID="24.04"\nID=ubuntu\nID_LIKE=debian\n' >"$BS_OS_RELEASE"
  bs_write_stubs "$BATS_FILE_TMPDIR/stubs"
  python3 -B -I -c '
import sys, zipfile
out = sys.argv[1]
for spec in sys.argv[2:]:
    name, path = spec.split("=", 1)
    with zipfile.ZipFile(out + "/" + name, "w") as z:
        info = zipfile.ZipInfo(path)
        info.external_attr = 0o755 << 16
        z.writestr(info, "#!/bin/sh\necho " + name + "\n")
' "$BS_ARCHIVES" "${BS_ARCHIVE_SPECS[@]}"
  while IFS= read -r line; do
    case "$line" in
      'sha256 '*)
        read -r _ name _ <<<"$line"
        [ -f "$BS_ARCHIVES/$name" ] || {
          echo "the pin hashes $name and BS_ARCHIVE_SPECS has no fixture for it" >&2
          return 1
        }
        echo "sha256 $name $(bs_sha256 "$BS_ARCHIVES/$name")"
        ;;
      *) printf '%s\n' "$line" ;;
    esac
  done <"$BS_PIN" >"$BS_TEST_PIN"
  export BS_ARCHIVES BS_TEST_PIN BS_OS_RELEASE
}

# PW_OS_RELEASE becomes an os-release of the given ID and VERSION_ID, quoted as Ubuntu writes them.
bs_os_release() {
  export PW_OS_RELEASE="$BATS_TEST_TMPDIR/os-release-$1-$2"
  printf 'NAME="%s"\nVERSION_ID="%s"\nID=%s\n' "$1" "$2" "$1" >"$PW_OS_RELEASE"
}

# stub_uname's uname (tests/lib/platform.bash), and a curl that serves the
# fixture named by the URL's last component and logs its command line to
# BS_CURL_LOG. A URL containing BS_CURL_404 answers 404; BS_CURL_SERVE replaces the bytes.
bs_write_stubs() {
  local stubs=$1
  load lib/platform
  stub_uname "$stubs"
  cat >"$stubs/curl" <<'EOF'
#!/usr/bin/env bash
ARGS="$*" url="" out=""
while [ "$#" -gt 0 ]; do
  case "$1" in -o) out=$2; shift ;; -*) ;; *) url=$1 ;; esac
  shift
done
echo "$ARGS" >>"$BS_CURL_LOG"
name=${url##*/}
case "$url" in *"${BS_CURL_404:-@none@}"*) src=/nonexistent ;; *) src="$BS_ARCHIVES/$name" ;; esac
[ -f "$src" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
cp "${BS_CURL_SERVE:-$src}" "$out"
EOF
  chmod +x "$stubs/curl"
}

# setup: a sandbox cache, and the file's stubs on PATH behind the test's own
# stubs directory, where a test adds any other stub.
bs_sandbox() {
  mkdir -p "$BATS_TEST_TMPDIR/stubs"
  PATH="$BATS_TEST_TMPDIR/stubs:$BATS_FILE_TMPDIR/stubs:$PATH"
  export BS_CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  : >"$BS_CURL_LOG"
  export PLAYWRIGHT_BROWSERS_PATH="$BATS_TEST_TMPDIR/browsers"
  BP="$PLAYWRIGHT_BROWSERS_PATH"
  unset PLAYWRIGHT_SKIP_BROWSER_GC PLAYWRIGHT_DOWNLOAD_HOST BS_CURL_404 BS_CURL_SERVE
  export STUB_UNAME=Linux STUB_UNAME_M=x86_64 STUB_UNAME_R=6.8.0 PW_OS_RELEASE="$BS_OS_RELEASE"
}

# setup_file, after bs_build_archives: BS_DEPLOYED, a first deploy of the test pin
# made by the script itself on the stubs' default Linux host, an Ubuntu 24.04, with its stdout in
# BS_DEPLOYED_OUT and its curl log in BS_DEPLOYED_CURL_LOG. Tests read it or copy
# it; none writes to it.
bs_build_deployed() {
  BS_DEPLOYED="$BATS_FILE_TMPDIR/deployed"
  BS_DEPLOYED_OUT="$BATS_FILE_TMPDIR/deployed.out"
  BS_DEPLOYED_CURL_LOG="$BATS_FILE_TMPDIR/deployed-curl.log"
  (
    unset PLAYWRIGHT_SKIP_BROWSER_GC PLAYWRIGHT_DOWNLOAD_HOST BS_CURL_404 BS_CURL_SERVE
    export PATH="$BATS_FILE_TMPDIR/stubs:$PATH" BS_CURL_LOG="$BS_DEPLOYED_CURL_LOG"
    : >"$BS_CURL_LOG"
    STUB_UNAME=Linux STUB_UNAME_M=x86_64 STUB_UNAME_R=6.8.0 PLAYWRIGHT_BROWSERS_PATH="$BS_DEPLOYED" \
      PW_OS_RELEASE="$BS_OS_RELEASE" "$BS_SCRIPT" --pin "$BS_TEST_PIN" >"$BS_DEPLOYED_OUT"
  )
  export BS_DEPLOYED BS_DEPLOYED_OUT BS_DEPLOYED_CURL_LOG
}

# BP becomes a copy of BS_DEPLOYED. A deploy writes the cache's own path into its
# client links and nowhere else, so each link is rewritten to name BP, as a
# deploy to BP writes it.
bs_copy_deployed() {
  local link
  cp -RP "$BS_DEPLOYED" "$BP"
  for link in "$BP"/.links/dotfiles-*; do
    printf '%s' "$BP/.dotfiles/clients/${link##*/dotfiles-}" >"$link"
  done
}

# A Mac of the given Darwin kernel (25 is macOS 26, 24 is 15, 23 is 14).
bs_as_mac() {
  export STUB_UNAME=Darwin STUB_UNAME_M=arm64 STUB_UNAME_R="${1:-27.0.0}"
}

# Nothing here may reach a cache outside the test's own sandbox.
bs_guard() {
  [[ ${PLAYWRIGHT_BROWSERS_PATH:-} == "$BATS_TEST_TMPDIR"/* ]] || {
    echo "refusing to run outside the test sandbox: ${PLAYWRIGHT_BROWSERS_PATH:-unset}" >&2
    return 1
  }
}

deploy() {
  bs_guard || return 1
  run --separate-stderr "$BS_SCRIPT" --pin "$BS_TEST_PIN" "$@"
}

# A finished install as Playwright leaves one: the executable and both markers.
bs_seed() {
  local dir="$1" exe="${2:-bin}"
  mkdir -p "$BP/$dir/$(dirname "$exe")"
  : >"$BP/$dir/$exe"
  chmod +x "$BP/$dir/$exe"
  : >"$BP/$dir/INSTALLATION_COMPLETE"
  : >"$BP/$dir/DEPENDENCIES_VALIDATED"
}

# Prints the unpacked pinned playwright-core, fetching it into BS_CORE_CACHE by
# the version and hash in the pin, read through the pin's own parser; a cached
# copy counts only for that exact pair. Exit 77 when the
# registry cannot be reached at all; any HTTP error or a differing hash is a
# failure. BS_FETCH_CURL replaces curl, for the cases that exercise this.
bs_core_fetch() {
  local ver sha dir tmp rc=0
  read -r ver sha < <("$BASH" -c 'source "$1/scripts/playwright-browsers/lib/pin.sh"; pin_load "$2"; echo "$PIN_LIBRARY_VERSION $PIN_LIBRARY_SHA256"' _ "$BS_ROOT" "$BS_PIN")
  dir="$BS_CORE_CACHE/$ver-$sha"
  if [ -f "$dir/package/cli.js" ]; then
    echo "$dir/package"
    return 0
  fi
  mkdir -p "$BS_CORE_CACHE"
  tmp="$(mktemp -d "$BS_CORE_CACHE/.fetch.XXXXXX")"
  "${BS_FETCH_CURL:-$BS_REAL_CURL}" -sS -f -m 120 -o "$tmp/core.tgz" "https://registry.npmjs.org/playwright-core/-/playwright-core-$ver.tgz" || rc=$?
  case "$rc" in
    0) ;;
    6 | 7 | 28 | 35 | 52 | 56) echo "no route to the npm registry (curl exit $rc)" >&2 && return 77 ;;
    *) echo "fetching playwright-core $ver failed (curl exit $rc)" >&2 && return 1 ;;
  esac
  [ "$(bs_sha256 "$tmp/core.tgz")" = "$sha" ] || {
    echo "playwright-core $ver does not hash to the pin's $sha" >&2
    return 1
  }
  tar -xzf "$tmp/core.tgz" -C "$tmp"
  mkdir -p "$dir"
  mv "$tmp/package" "$dir/package" 2>/dev/null || true
  rm -rf "${tmp:?}"
  echo "$dir/package"
}

# CORE is the pinned playwright-core, or the test skips for want of node or a
# route to the registry.
bs_need_core() {
  local rc=0
  command -v node >/dev/null 2>&1 || skip "node is not on PATH"
  CORE="$(bs_core_fetch)" || rc=$?
  [ "$rc" -ne 77 ] || skip "the npm registry cannot be reached from this host"
  [ "$rc" -eq 0 ] || return 1
}

# Playwright's own CLI against the sandbox, with downloads pointed at a closed port.
bs_playwright() {
  bs_guard || return 1
  PLAYWRIGHT_DOWNLOAD_HOST=http://127.0.0.1:1 run node "$CORE/cli.js" "$@"
}
