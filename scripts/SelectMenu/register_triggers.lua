--[[
SelectMenu for OpenMW.
Copyright (C) 2026 Erin Pentecost

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as
published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
]]
local input      = require('openmw.input')
local async      = require("openmw.async")
local interfaces = require("openmw.interfaces")


local storage = require("openmw.storage")
local bindings = storage.playerSection("OMWInputBindings")


local function init()
    --- delete all other activate buttons
    for id, binding in pairs(bindings:asTable()) do
        print("Removing default bindings for Activate trigger...")
        if binding.type == "trigger" and binding.key == "Activate" then
            bindings:remove(id)
        end
    end
    --- add this mod's activate button
    input.registerTriggerHandler("Activate", async:callback(
        function() interfaces.SelectMenu.onActivate() end
            ))
end

return {
    engineHandlers = {
        onInit = init,
        onLoad = init,
    },
}
