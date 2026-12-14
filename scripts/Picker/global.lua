--[[
Picker for OpenMW.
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
local settings   = require("scripts.Picker.settings.settings")
local world                  = require("openmw.world")
local types               = require("openmw.types")
local core = require("openmw.core")
local MOD_NAME               = require("scripts.Picker.ns")
local interfaces = require("openmw.interfaces")
local activationInterface = interfaces.Activation

local function getRecord(entity)
    return entity.type.records[entity.recordId]
end

local validTypes = {
    [types.Activator] = true,
    [types.Apparatus] = true,
    [types.Armor] = true,
    [types.Book] = true,
    [types.Clothing] = true,
    [types.Container] = true,
    [types.Door] = true,
    [types.Ingredient] = true,
    [types.Item] = true,
    [types.Light] = true,
    [types.Lockpick] = true,
    [types.Miscellaneous] = true,
    [types.Potion] = true,
    [types.Probe] = true,
    [types.Repair] = true,
    [types.Weapon] = true,
}

local selectedObjectByPlayer = {}

local function activationHandler(object, actor)
    if selectedObjectByPlayer[actor.id] == nil then
        settings.debugPrint("No activation block. Allowing activation of %s", tostring(getRecord(object).id))
        -- don't override anything if not in picker.
        return true
    end
    if object ~= selectedObjectByPlayer[actor.id] then
        settings.debugPrint("Preventing activation of %s", tostring(getRecord(object).id))
        return false
    end
    -- allow activation
    settings.debugPrint("Allowing activation of %s", tostring(getRecord(object).id))
    return true
end

local function addActivationHandler()
    for t, _ in pairs(validTypes) do
        activationInterface.addHandlerForType(t, activationHandler)
    end
end
addActivationHandler()

local function onPause()
    if settings.admin.pause then
        world.pause(MOD_NAME)
    end
end

local function onUnpause()
    if settings.admin.pause then
        world.unpause(MOD_NAME)
    end
end

local function onRotate(data)
    data.object:teleport(data.object.cell, data.object.position, data.rotation)
end

---@class delayFn
---@field fn function
---@field delay number

---@type delayFn[]
local delayedFns = {}

local function onActivate(data)
    settings.debugPrint("disabling activations for player except for "..getRecord(data.entity).name)
    selectedObjectByPlayer[data.player.id] = data.entity
    --settings.debugPrint("onActivate(" .. aux_util.deepToString(data, 3) .. ")...")
    if world.isWorldPaused() then
        settings.debugPrint("paused; scheduling next-frame activate")
        table.insert(delayedFns, {
            fn = function()
                settings.debugPrint("activating "..getRecord(data.entity).name)
                data.entity:activateBy(data.player)
            end,
            delay = 1/60,
        })
    else
        settings.debugPrint("activating "..getRecord(data.entity).name)
        data.entity:activateBy(data.player)
    end

    table.insert(delayedFns, {
        fn = function()
            if selectedObjectByPlayer[data.player.id] == data.entity then
                settings.debugPrint("re-enabling activations for player")
                selectedObjectByPlayer[data.player.id] = nil
            end
    end,
    delay = 2,
    })
end

local function onUpdate(dt)
    if #delayedFns == 0 then
        return
    end
    ---@type delayFn[]
    local replace = {}
    for _, dfn in pairs(delayedFns) do
        if dfn.delay <= 0 then
            dfn.fn()
        else
            dfn.delay = dfn.delay - dt
            table.insert(replace, dfn)
        end
    end
    delayedFns = replace
end

local function onAllowActivations(data)
    if data.allow then
        settings.debugPrint("disabling all activations for player")
        selectedObjectByPlayer[data.player.id] = true
    else
        settings.debugPrint("enabling all activations for player")
        selectedObjectByPlayer[data.player.id] = nil
    end
end

return {
    eventHandlers = {
        [MOD_NAME .. "onPause"] = onPause,
        [MOD_NAME .. "onUnpause"] = onUnpause,
        [MOD_NAME .. "onRotate"] = onRotate,
        [MOD_NAME .. "onActivate"] = onActivate,
        [MOD_NAME .. "onAllowActivations"] = onAllowActivations,
    },
    engineHandlers = {
        onUpdate = onUpdate,
    }
}
