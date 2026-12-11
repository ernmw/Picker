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
local settings   = require("scripts.SelectMenu.settings.settings")
local input      = require('openmw.input')
local async      = require("openmw.async")
local interfaces = require("openmw.interfaces")
local camera     = require("openmw.camera")
local core       = require("openmw.core")
local pself       = require("openmw.self")
local MOD_NAME   = require("scripts.SelectMenu.ns")

local inSelectMenu = false
local currentTarget = nil

local function getRecord(entity)
    return entity.type.records[entity.recordId]
end

local function enterSelectMenu()
    settings.debugPrint("Entering SelectMenu... ")
    inSelectMenu = true
    --- TODO: find current target
    currentTarget = nil
end

local function exitSelectMenu()
    settings.debugPrint("Exiting SelectMenu... ")
    inSelectMenu = false
    currentTarget = nil
end

local function onActivate()
    if settings.admin.disable then
        return
    end
    if inSelectMenu then
        if currentTarget then
            settings.debugPrint("Activating " .. tostring(getRecord(currentTarget).name))
            core.sendGlobalEvent(MOD_NAME .. "onActivate", {
                entity = currentTarget,
                player = pself,
            })
        end
        exitSelectMenu()
        return
    end
    local target = camera.getFocusRay().hitObject
    if target then
        settings.debugPrint("Activating " .. tostring(getRecord(target).name))
        core.sendGlobalEvent(MOD_NAME .. "onActivate", {
            entity = target,
            player = pself,
        })
    else
        enterSelectMenu()
    end
end

return {
    interfaceName = MOD_NAME,
    interface = {
        onActivate = onActivate
    }
}
