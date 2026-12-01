require("layout")

-- Rex resumes no program after a server restart, Claude Code included: each pane comes back as a shell in its folder.
-- Rex builds without program resume have no rex.set, and calling it there would stop init.lua with an error.
if rex.set then rex.set("resume.defaults", false) end

-- On a host that runs agent slots, agent-slot's install links agent-slots.lua and slot-startup.lua here. Its start-up
-- step restores the operator's own tabs with rexurrect before it gives every live slot its tab, since a slot tab opened
-- first would make rexurrect restore a second copy of that repo's session. Elsewhere rexurrect restores on its own.
local config_home = os.getenv("XDG_CONFIG_HOME")
if config_home == nil or config_home == "" then config_home = os.getenv("HOME") .. "/.config" end
local startup = io.open(config_home .. "/rex/slot-startup.lua", "r")
if startup then
  startup:close()
  require("agent-slots")
  require("slot-startup")
else
  local r = rex.exec({ os.getenv("HOME") .. "/.local/bin/rexurrect", "auto-restore" }, { env = { REXURRECT_STATE_DIR = os.getenv("HOME") .. "/.local/state/rexurrect" } })
  if r then io.stderr:write(r.stderr) end
end
