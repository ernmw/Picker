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

local pself = require("openmw.self")
local types = require("openmw.types")
local MOD_NAME   = require("scripts.Picker.ns")

local isOwnedCache = {}
local function clearCache()
    isOwnedCache = {}
end

local function atLeastRank(npc, factionID, rank)
    local inFaction = false
    for _, foundID in pairs(types.NPC.getFactions(npc)) do
        if foundID == factionID then
            inFaction = true
            break
        end
    end
    if inFaction == false then
        return false
    end

    local selfRank = types.NPC.getFactionRank(npc, factionID)
    if selfRank == nil then
        return false
    elseif (rank == nil) then
        return true
    else
        return selfRank >= rank
    end
end

local function isOwned(entity)
    if entity == nil then
        return false
    end
    local entityId = entity.id
    local cached = isOwnedCache[entityId]
    if cached ~= nil then
        return cached
    end

    local result = false
    if entity.baseType == types.Actor then
        result = false
    elseif entity.owner == nil then
        result = false
    elseif entity.owner.recordId ~= nil then
        result = true
    elseif entity.owner.factionId ~= nil then
        if atLeastRank(pself, entity.owner.factionId, entity.owner.factionRank) == false then
            result = true
        end
    end

    isOwnedCache[entityId] = result
    return result
end

return {
    interfaceName = MOD_NAME.."Ownership",
    interface = {
        isOwned = isOwned,
        clearCache = clearCache,
    },
}
