require("layout")

-- On a host that runs agent slots, agent-slot's install links agent-slots.lua and slot-startup.lua here. Its start-up
-- step gives every live slot and running prime its tab.
local config_home = os.getenv("XDG_CONFIG_HOME")
if config_home == nil or config_home == "" then config_home = os.getenv("HOME") .. "/.config" end
local startup = io.open(config_home .. "/rex/slot-startup.lua", "r")
if startup then
  startup:close()
  require("agent-slots")
  require("slot-startup")
end
