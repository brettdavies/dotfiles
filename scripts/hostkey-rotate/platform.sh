#!/usr/bin/env bash
# The per-platform part of hostkey-rotate's root side, and tailscaled's. hostkey-rotate.sh streams host.sh,
# swap.sh, and this file to `bash -s` as root on the target, where macOS's sudo runs /bin/bash 3.2, so it uses no
# bash 4 construct. Every absolute path is prefixed with $R, which is HOSTKEY_ROOT in the tests.
# shellcheck disable=SC2034,SC2154 # host.sh, first in the stream, sets R, NAME, and REC, and reads PLATFORM

# platform: sets PLATFORM to debian, unraid, or macos.
platform() {
  OS=$(uname -s)
  if [ "$OS" = Darwin ]; then
    PLATFORM=macos
  elif [ -e "$R/etc/unraid-version" ]; then
    PLATFORM=unraid
  elif grep -qw debian "$R/etc/os-release" 2>/dev/null; then
    PLATFORM=debian
  else
    die 3 unsupported-platform "$NAME runs $OS without a Debian /etc/os-release or Unraid" \
      "rotate this host's key by hand; the script knows Debian, Unraid, and macOS"
  fi
}

# need_sshd: OpenSSH, not Dropbear, serves this host.
need_sshd() {
  [ ! -e "$R/etc/dropbear" ] || [ -e "$R/etc/ssh/sshd_config" ] \
    || die 3 unsupported-sshd "$NAME serves SSH with Dropbear, which has no HostKey line to pin" \
      "rotate Dropbear's key by hand"
}

# hostkey_line add|remove: the line that makes /etc/ssh/ssh_host_rsa_key the only key sshd serves.
hostkey_line() {
  local f line="HostKey /etc/ssh/ssh_host_rsa_key"
  if [ "$PLATFORM" != unraid ]; then
    f="$R/etc/ssh/sshd_config.d/10-hostkey-rsa.conf"
    if [ "$1" = add ]; then printf '%s\n' "$line" >"$f"; else rm -f "$f"; fi
    return 0
  fi
  for f in "$R/boot/config/ssh/sshd_config" "$R/etc/ssh/sshd_config"; do
    if [ "$1" = add ]; then
      grep -qxF "$line" "$f" && continue
      awk -v l="$line" '!done && tolower($1) == "match" { print l; done = 1 } { print } END { if (!done) print l }' \
        "$f" >"$f.hostkey-rotate"
    else
      grep -vxF "$line" "$f" >"$f.hostkey-rotate" || true
    fi
    cat "$f.hostkey-rotate" >"$f"
    rm -f "$f.hostkey-rotate"
  done
}

reload_sshd() {
  case $PLATFORM in
    debian) if systemctl is-active --quiet ssh.service; then systemctl reload ssh.service; fi ;;
    unraid) "$R/etc/rc.d/rc.sshd" reload >/dev/null ;;
    macos) ;;
  esac
}

# restart_tailscaled: in five seconds, so the ssh session that runs swap is not cut by it.
restart_tailscaled() {
  case $PLATFORM in
    # A transient timer stays loaded after it fires, so each run needs a unit name of its own.
    debian) systemd-run --on-active=5 --unit="hostkey-rotate-tailscaled-$$" systemctl restart tailscaled >/dev/null ;;
    unraid) setsid sh -c "sleep 5; $R/etc/rc.d/rc.tailscale restart" </dev/null >/dev/null 2>&1 & ;;
    macos) ;;
  esac
}

# The trash-cli apt installs on Debian, so every platform runs the version R0.6 checked.
TC_FROM=(--no-config --from trash-cli==0.17.1.14)
# tc COMMAND ARGS...: a trash-cli command as root, into root's own trash whatever HOME sudo kept.
tc() {
  local home=/root uvx=$R/root/.local/bin/uvx
  [ "$PLATFORM" != macos ] || home=/var/root uvx=$R/opt/homebrew/bin/uvx
  if [ "$PLATFORM" = debian ]; then
    HOME=$R$home "$@"
  else
    HOME=$R$home "$uvx" "${TC_FROM[@]}" "$@"
  fi
}
# tc_cmd COMMAND ARGS...: the line tc runs, for the operator to run as root.
tc_cmd() {
  case $PLATFORM in
    unraid) printf 'HOME=/root /root/.local/bin/uvx %s %s' "${TC_FROM[*]}" "$*" ;;
    macos) printf 'HOME=/var/root /opt/homebrew/bin/uvx %s %s' "${TC_FROM[*]}" "$*" ;;
    *) printf '%s' "$*" ;;
  esac
}

have_trash() {
  case $PLATFORM in
    debian) command -v trash-put >/dev/null ;;
    unraid) [ -x "$R/root/.local/bin/uvx" ] ;;
    macos) [ -x "$R/opt/homebrew/bin/uvx" ] ;;
  esac
}
# need_trash: trash-cli is there for root, before anything changes.
need_trash() { have_trash || die 3 trash-missing "no trash-cli for root on $NAME ($PLATFORM)" "$(trash_install)"; }

trash_install() {
  case $PLATFORM in
    debian) echo "sudo apt install trash-cli, then $(cmd "$OP")" ;;
    unraid) echo "copy uv's static musl binary to /root/.local/bin/uvx on $NAME (runbook R0.6), then $(cmd "$OP")" ;;
    macos) echo "brew install uv, then $(cmd "$OP")" ;;
  esac
}

# varroot ARGS: sets VR, tailscaled's var root, from its argument string; empty when --state names a file outside
# a directory named tailscale, since nothing then says where tailscaled keeps its own keys.
varroot() {
  local w prev="" sd="" st="" dir
  set -f
  for w in $1; do
    case $prev in --statedir | -statedir) sd=$w ;; --state | -state) st=$w ;; esac
    case $w in --statedir=* | -statedir=*) sd=${w#*=} ;; --state=* | -state=*) st=${w#*=} ;; esac
    prev=$w
  done
  set +f
  VR=""
  if [ -n "$sd" ]; then
    VR=$sd
  elif [ -n "$st" ]; then
    dir=${st%/*}
    case $st in /*/*) ;; *) dir="" ;; esac
    [ "$(printf '%s' "${dir##*/}" | tr '[:upper:]' '[:lower:]')" != tailscale ] || VR=$dir
  else
    VR=/var/lib/tailscale
  fi
}

# tailscale: TS for check's line, TS_OWN for an RSA key of tailscaled's own, TS_AFTER for its start against the
# record, which a swap writes before it schedules the restart.
tailscale() {
  local start
  TS="not running" TS_OWN="" TS_AFTER=n/a TS_PID=""
  TS_PID=$(pgrep -xo tailscaled 2>/dev/null) || return 0
  varroot "$(ps -o args= -p "$TS_PID")"
  [ -z "$VR" ] || [ ! -e "$R$VR/ssh/ssh_host_rsa_key" ] || TS_OWN=$VR/ssh/ssh_host_rsa_key
  if [ -e "$R$REC" ]; then
    start=$(($(date +%s) - $(ps -o etimes= -p "$TS_PID")))
    TS_AFTER=no
    [ "$start" -lt "$(date -r "$R$REC" +%s)" ] || TS_AFTER=yes
  fi
  TS="var root ${VR:-none (own-key test not applicable)}, own RSA key: ${TS_OWN:-none}, started after swap: $TS_AFTER"
}
no_ts_key() {
  [ -z "$TS_OWN" ] || die 3 tailscale-own-keys "tailscaled on $NAME holds an RSA host key of its own, $TS_OWN, and serves it" \
    "as root on $NAME: $(tc_cmd trash-put "$TS_OWN"), then $(ts_restart), then $(cmd "$OP")"
}
ts_restart() { if [ "$PLATFORM" = unraid ]; then printf '/etc/rc.d/rc.tailscale restart'; else printf 'systemctl restart tailscaled'; fi; }
