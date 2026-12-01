#!/usr/bin/env bats
# The Rex config package: init.lua, layout.lua, and the Linux server's tab-numbers.lua. agent-slot's own Lua,
# agent-slots.lua and slot-startup.lua, comes from its install, not from this package. CI has no Lua and no Rex, so these
# hold the files to their contracts by text; `rex config check` loads them for real.
#
# Run: bats tests/rex-config.bats

REX_DIR="$BATS_TEST_DIRNAME/../stow/rex/dot-config/rex"
INIT="$REX_DIR/init.lua"
LAYOUT="$REX_DIR/layout.lua"
NUMBERS="$REX_DIR/tab-numbers.lua"

@test "init.lua loads agent-slot's Lua only where its install linked it, else restores with rexurrect, and starts no follow loop" {
  grep -qx 'require("layout")' "$INIT"
  grep -q '"/rex/slot-startup.lua"' "$INIT"
  grep -qx '  require("agent-slots")' "$INIT"
  grep -qx '  require("slot-startup")' "$INIT"
  [ "$(grep -c 'require("agent-slots")' "$INIT")" -eq 1 ]
  grep -q 'rex.exec({ os.getenv("HOME") .. "/.local/bin/rexurrect", "auto-restore" }' "$INIT"
  grep -q 'REXURRECT_STATE_DIR = os.getenv("HOME") .. "/.local/state/rexurrect"' "$INIT"
  [ "$(grep -c '/Users/' "$INIT")" -eq 0 ]
  run grep -n 'follow' "$INIT"
  [ "$status" -eq 1 ]
}

@test "this package ships none of agent-slot's own Lua" {
  local name
  for name in agent-slots agent-slot-layout slot-startup; do
    [ ! -e "$REX_DIR/$name.lua" ] || {
      echo "$name.lua comes from agent-slot's install; a copy here would hold that path as a foreign file"
      return 1
    }
  done
}

@test "init.lua turns off every program resume rule Rex ships, only on builds that have rex.set" {
  grep -qx 'if rex.set then rex.set("resume.defaults", false) end' "$INIT"
  [ "$(grep -v '^ *--' "$INIT" | grep -c 'rex\.set')" -eq 1 ]
}

@test "layout.lua keeps both dev layout actions, their ratios, programs, and focus" {
  grep -q 'name = "dev_layout",' "$LAYOUT"
  grep -q 'title = "New Dev Layout Tab",' "$LAYOUT"
  grep -q 'name = "dev_layout_here",' "$LAYOUT"
  grep -q 'title = "Dev Layout Around Pane",' "$LAYOUT"
  grep -qx 'local SIDE_RATIO = 0.33' "$LAYOUT"
  grep -qx 'local BOTTOM_RATIO = 0.33' "$LAYOUT"
  grep -q 'pane(cwd, "y")' "$LAYOUT"
  grep -q 'pane(cwd, "lazygit")' "$LAYOUT"
  grep -q 'rex.session.focus_block{ block_id = w.block_ids\[2\] }' "$LAYOUT"
}

@test "the tab-number watcher hears window moves and new sessions, numbers existing tabs first, and writes only a wrong prefix" {
  local event
  for event in window_created window_closed window_label_changed session_view_changed session_created; do
    grep -q "\"$event\"" "$NUMBERS" || { echo "no handler for $event"; return 1; }
  done
  grep -q 'rex.after(0, function()' "$NUMBERS"
  grep -q 'rex.call("session.list")' "$NUMBERS"
  grep -qx '    if w.label ~= want then' "$NUMBERS"
  grep -qx '  while rest:find(NUMBER_PREFIX) do rest = rest:gsub(NUMBER_PREFIX, "", 1) end' "$NUMBERS"
}
