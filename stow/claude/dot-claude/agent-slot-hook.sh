#!/usr/bin/env bash
# Usage: ~/.claude/agent-slot-hook.sh <hook script>
#
# settings.json names each of agent-slot's slot hooks through this wrapper. The hooks are agent-slot's, linked into
# ~/.claude by its install, and settings.json is deployed to every host, so on a host without the install the wrapper
# exits 0 and prints nothing. Where ~/.local/bin/agent-slot exists, the hook replaces this process, so it reads Claude's
# payload on the same stdin and its exit status, a deny's 2 included, is the hook's own; a missing hook fails loudly.
[[ -e $HOME/.local/bin/agent-slot ]] || exit 0
exec "$HOME/.claude/${1:?usage: agent-slot-hook.sh <hook script>}"
