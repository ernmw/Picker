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
local interfaces = require("openmw.interfaces")
local storage    = require("openmw.storage")
local MOD_NAME   = require("scripts.Picker.ns")
local async      = require("openmw.async")

local function groupKey(groupName)
    return 'Settings/' .. MOD_NAME .. '/' .. groupName
end

local carouselDirections = { "vertical", "horizontal" }
local carouselLocations = { "default", "opposite" }
local cameraBehavior = { "stop", "nearest", "ignore" }
local moveBehavior = {"cycle","stop","ignore"}

local adminGroupKey     = groupKey("Admin")
local gameplayGroupKey   = groupKey("Gameplay")

local lookupFuncTable   = {
    __index = function(table, key)
        if not rawget(table, "section") then
            table.section = table.getSection(table.groupKey)
            table.cached = table.section:asTable()

            table.section:subscribe(async:callback(function(_, key)
                table.cached[key] = table.section:get(key)
            end))
        end

        if key == "subscribe" then
            return function(callback)
                print("Subscribed to " .. tostring(table.groupKey) .. ".")
                return table.section.subscribe(table.section, callback)
            end
        elseif key == "section" then
            return table.section
        elseif key == "groupKey" then
            return table.groupKey
        end
        -- fall through to cached settings section
        local val = table.cached[key]
        if val ~= nil then
            return val
        else
            --print("cached settings: " .. aux_util.deepToString(table.cached, 3))
            --print("current settings: " .. aux_util.deepToString(table.section:asTable(), 3))
            error("unknown setting: " .. tostring(table.groupKey) .. " - " .. tostring(key))
            return nil
        end
    end,
}

--- lazilly-inited cached settings container
---@param groupKeyParam string
---@return table
local function newContainer(groupKeyParam, getSection)
    local container = {
        groupKey = groupKeyParam,
        getSection = getSection,
    }
    setmetatable(container, lookupFuncTable)
    return container
end

local gameplayContainer = newContainer(gameplayGroupKey, storage.playerSection)
local adminContainer = newContainer(adminGroupKey, storage.globalSection)

local function debugPrint(str, ...)
    if adminContainer.debugMode then
        local arg = { ... }
        if arg ~= nil then
            print(string.format("DEBUG: " .. str, table.unpack(arg)))
        else
            print("DEBUG: " .. str)
        end
    end
end

local function playerInit()
    interfaces.Settings.registerPage {
        key = MOD_NAME,
        l10n = MOD_NAME,
        name = "name",
        description = "description"
    }

    interfaces.Settings.registerGroup {
        key = gameplayGroupKey,
        l10n = MOD_NAME,
        name = "modSettingsGameplayTitle",
        page = MOD_NAME,
        permanentStorage = true,
        order = 10,
        settings = { {
            key = "force1stperson",
            name = "force1stperson_name",
            description = "force1stperson_description",
            default = false,
            renderer = "checkbox"
        }, {
            key = "volume",
            name = "volume_name",
            description = "volume_description",
            default = 1,
            renderer = "number",
            argument = {
                integer = false,
                min = 0,
                max = 1,
            }
        },
        {
            key = "showcontainers",
            name = "showcontainers_name",
            description = "showcontainers_description",
            default = true,
            renderer = "checkbox"
        },
        {
            key = "showdoors",
            name = "showdoors_name",
            description = "showdoors_description",
            default = true,
            renderer = "checkbox"
        },
        {
            key = "cameraBehavior",
            name = "cameraBehavior_name",
            description = "cameraBehavior_description",
            default = cameraBehavior[1],
            renderer = "select",
            argument = {
                disabled = false,
                l10n = MOD_NAME,
                items = cameraBehavior,
            },
        },
        {
            key = "moveBehavior",
            name = "moveBehavior_name",
            description = "moveBehavior_description",
            default = moveBehavior[1],
            renderer = "select",
            argument = {
                disabled = false,
                l10n = MOD_NAME,
                items = moveBehavior,
            },
        },
        {
            key = "carouselCount",
            name = "carouselCount_name",
            description = "carouselCount_description",
            default = 5,
            renderer = "number",
            argument = {
                integer = true,
                min = 0,
                max = 15,
            },
        }, {
            key = "carouselOrientation",
            name = "carouselOrientation_name",
            default = carouselDirections[1],
            renderer = "select",
            argument = {
                disabled = false,
                l10n = MOD_NAME,
                items = carouselDirections,
            },
        }, {
            key = "carouselLocation",
            name = "carouselLocation_name",
            default = carouselLocations[1],
            renderer = "select",
            argument = {
                disabled = false,
                l10n = MOD_NAME,
                items = carouselLocations,
            },
        },
        {
                key = "carouselBackgroundOpacity",
                name = "carouselBackgroundOpacity_name",
                default = 0.2,
                renderer = "number",
                argument = {
                    integer = false,
                    min = 0,
                    max = 1,
                },
        },
        }
    }
end

local function globalInit()
    interfaces.Settings.registerGroup {
        key = adminGroupKey,
        l10n = MOD_NAME,
        name = "modSettingsAdminTitle",
        page = MOD_NAME,
        permanentStorage = true,
        order = 15,
        settings = { {
            key = "disable",
            name = "disable_name",
            description = "disable_description",
            default = false,
            renderer = "checkbox"
        }, {
            key = "debugMode",
            name = "debugMode_name",
            description = "debugMode_description",
            default = false,
            renderer = "checkbox"
        }, {
            key = "pause",
            name = "pause_name",
            description = "pause_description",
            default = true,
            renderer = "checkbox"
        }
        }
    }
end

---@alias SettingContainer table

---@class Settings
---@field playerInit fun()
---@field globalInit fun()
---@field admin SettingContainer
---@field gameplay SettingContainer

---@type Settings
return {
    playerInit = playerInit,
    globalInit = globalInit,
    gameplay = gameplayContainer,
    admin = adminContainer,
    debugPrint = debugPrint,
}
