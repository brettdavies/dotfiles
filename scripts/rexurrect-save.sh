#!/usr/bin/env bash
# Usage: scripts/rexurrect-save.sh
#
# Saves the operator's own Rex tabs with `rexurrect save`, but only into a Rex server that agent-slot-rex's start-up
# step has finished restoring them into. rexurrect's save first restores into any server instance it has not restored
# into, and once the start-up step's reconcile has opened every repo session, that restore would open a second copy of
# each one. So the step's record (~/.local/state/agent-slot-rex/startup.json) must name the running instance, and
# rexurrect's restored-instances must list it, which it does not after a restore that was skipped or whose every
# attempt failed. rexurrect-save.timer runs this every 2 minutes, and rex-server.service runs it as it stops.
#
# Exit 0 when it saved, when no Rex server answers, and while the start-up step has not recorded the running server;
# 1 when the save fails or rexurrect is missing, and when the step recorded the running server but rexurrect never
# restored into it, which only a restart of the Rex server clears; 2 when given any argument.

set -euo pipefail

# The record and rexurrect are found as agent-slot-rex and rexurrect find them, under their own overrides.
STATE_HOME=${XDG_STATE_HOME:-$HOME/.local/state}
STARTUP_RECORD=${AGENT_SLOT_REX_STATE_DIR:-$STATE_HOME/agent-slot-rex}/startup.json
RESTORED=${REXURRECT_STATE_DIR:-$STATE_HOME/rexurrect}/restored-instances
REXURRECT=${AGENT_SLOT_REX_REXURRECT:-$HOME/.local/bin/rexurrect}
SAVE_BOUND=60

if (($#)); then
  echo "ERROR: rexurrect-save.sh takes no arguments, and was given: $*" >&2
  exit 2
fi

if ! status=$(timeout --kill-after=2 20 rex --autostart=false server status </dev/null 2>/dev/null); then
  echo "NOTE: no Rex server answers, so there is nothing to save"
  exit 0
fi
read -r instance < <(awk '$1 == "instance:" { print $2 }' <<<"$status") || true
if [[ -z ${instance:-} ]]; then
  echo "ERROR: rex server status named no instance, so the save cannot tell which server it would save" >&2
  exit 1
fi

json=$(command -v jaq || command -v jq) || {
  echo "ERROR: neither jaq nor jq is installed, so the start-up record cannot be read; install one with: brew install jaq" >&2
  exit 1
}
IFS=$'\t' read -r recorded outcome < <("$json" -r '[.instance // "", .rexurrect // ""] | @tsv' "$STARTUP_RECORD" \
  2>/dev/null) || true
if [[ ${recorded:-} != "$instance" ]]; then
  echo "NOTE: the start-up step has not yet restored the operator's tabs into Rex server instance $instance; the next save tries again"
  exit 0
fi
if ! awk -v i="$instance" '$1 == i { found = 1 } END { exit !found }' "$RESTORED" 2>/dev/null; then
  echo "ERROR: the start-up step recorded rexurrect's restore into Rex server instance $instance as ${outcome:-unknown}, \
and rexurrect never restored into it, so a save would open a second copy of every session beside the open ones. A \
restart of the Rex server runs the step again: systemctl --user restart rex-server.service" >&2
  exit 1
fi

if [[ ! -x $REXURRECT ]]; then
  echo "ERROR: rexurrect is not installed at $REXURRECT; install it with: cd ~/dotfiles && scripts/rexurrect-deploy.sh" >&2
  exit 1
fi
save_status=0
timeout --kill-after=2 "$SAVE_BOUND" "$REXURRECT" save </dev/null || save_status=$?
case $save_status in
  0) echo "saved the operator's own tabs in Rex server instance $instance" ;;
  124 | 137)
    echo "ERROR: rexurrect save did not finish within $SAVE_BOUND s; its log is ${RESTORED%/*}/rexurrect.log" >&2
    exit 1
    ;;
  *)
    echo "ERROR: rexurrect save exited $save_status; its log is ${RESTORED%/*}/rexurrect.log" >&2
    exit 1
    ;;
esac
