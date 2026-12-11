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
local camera = require('openmw.camera')
local util = require('openmw.util')
local pself = require("openmw.self")

-- A TargetCollection is a lazily filtered, spatially sorted list of game objects.
-- After sorting, the cursor starts on the object closest to the center of the view,
-- and previous()/next() walk left/right (by yaw) from there.
TargetCollection = {}

function TargetCollection:new(gameObjects, filterFn)
    local collection = {
        gameObjects = gameObjects,
        sorted = false,
        currentIdx = 0,
        -- bestWeight is how well-centered the best target is. Higher is better.
        bestWeight = -math.huge,
        filterFn = filterFn or function(e) return true end,
    }
    setmetatable(collection, self)
    self.__index = self
    return collection
end

-- targetWeight is the cosine of the angle between the view direction
-- and the direction to the entity. 1 means dead center.
local function targetWeight(entity)
    local facing = camera.viewportToWorldVector(util.vector2(0.5, 0.5)):normalize()
    local toEntity = entity:getBoundingBox().center - camera.getPosition()
    if toEntity:length() < 1 then
        return 1
    end
    return facing:dot(toEntity:normalize())
end

local function xyDirection(from, to)
    return util.vector2(to.x - from.x, to.y - from.y):normalize()
end

function TargetCollection:sort()
    if self.sorted then
        return
    end
    self.sorted = true

    -- cast to list.
    local filtered = {}
    for _, e in ipairs(self.gameObjects) do
        if self.filterFn(e) then
            table.insert(filtered, e)
        end
    end
    self.gameObjects = filtered

    if #self.gameObjects == 0 then
        return
    end

    -- find the most-probable target: the one closest to the crosshair.
    local bestTarget = nil
    local bestTargetWeight = -math.huge
    for _, e in ipairs(self.gameObjects) do
        local w = targetWeight(e)
        if w > bestTargetWeight then
            bestTargetWeight = w
            bestTarget = e
        end
    end
    self.bestWeight = bestTargetWeight

    -- sort everything by yaw relative to the best target.
    -- left of best is negative, right of best is positive.
    local origin = pself:getBoundingBox().center
    local bestDir = xyDirection(origin, bestTarget:getBoundingBox().center)
    local weight = {}
    for _, e in ipairs(self.gameObjects) do
        local center = e:getBoundingBox().center
        if e == bestTarget then
            weight[e.id] = 0
        else
            local dir = xyDirection(origin, center)
            local cross = bestDir.x * dir.y - bestDir.y * dir.x
            local dot = bestDir:dot(dir)
            -- counter-clockwise (left) is a positive angle, so flip it.
            -- z is a tiebreaker for things stacked on shelves.
            weight[e.id] = (-1) * math.atan2(cross, dot) - center.z * 1e-6
        end
    end
    table.sort(self.gameObjects, function(a, b) return weight[a.id] < weight[b.id] end)

    for i, e in ipairs(self.gameObjects) do
        if e == bestTarget then
            self.currentIdx = i
            break
        end
    end
end

-- current returns the object under the cursor. For a fresh collection, that
-- is the best-centered object.
function TargetCollection:current()
    self:sort()
    if #(self.gameObjects) == 0 then
        return nil
    end
    if self.filterFn(self.gameObjects[self.currentIdx]) ~= true then
        table.remove(self.gameObjects, self.currentIdx)
        if self.currentIdx > #(self.gameObjects) then
            self.currentIdx = 1
        end
        return self:current()
    end
    return self.gameObjects[self.currentIdx]
end

function TargetCollection:next()
    self:sort()
    if #(self.gameObjects) == 0 then
        return nil
    end
    self.currentIdx = self.currentIdx + 1
    if self.currentIdx > #(self.gameObjects) then
        self.currentIdx = 1
    end
    return self:current()
end

function TargetCollection:previous()
    self:sort()
    if #(self.gameObjects) == 0 then
        return nil
    end
    self.currentIdx = self.currentIdx - 1
    if self.currentIdx <= 0 then
        self.currentIdx = #(self.gameObjects)
    end
    return self:current()
end

return {
    TargetCollection = TargetCollection
}
