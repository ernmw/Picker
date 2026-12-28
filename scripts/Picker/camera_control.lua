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
local input = require("openmw.input")
local util = require("openmw.util")

--- Tracks intentional camera movement while the picker is open.
---
--- OpenMW resolves action values immediately before onFrame, so reading
--- LookLeftRight/LookUpDown gives the same input used by the built-in camera.
--- Mouse-look is included separately because it is reported as per-frame
--- movement rather than as a held action value.

local CameraControl = {}
CameraControl.__index = CameraControl

local ACTION_DEADZONE = 0.12
local MOUSE_DEADZONE = 0.5

-- How long fully deflected camera input must be held before it is considered
-- an intentional camera command.
local ENGAGE_SECONDS = 0.025
-- to keep looking with gamepad stick or make a swing with mouse for larger steps
local REPEAT_ENGAGE_SECONDS = ENGAGE_SECONDS * 6

-- Input direction is kept briefly after release so one-frame direction changes
-- do not make the accumulator flicker.
local DECAY_HALF_LIFE = 0.04
local MAX_FRAME_SECONDS = 0.1

local function clamp(x, lo, hi)
    return math.max(lo, math.min(hi, x))
end

local function sign(x)
    if x > 0 then
        return 1
    elseif x < 0 then
        return -1
    end
    return 0
end

local function applyDeadzone(value)
    local magnitude = math.abs(value)
    if magnitude < ACTION_DEADZONE then
        return 0
    end
    return sign(value) * ((magnitude - ACTION_DEADZONE) / (1 - ACTION_DEADZONE))
end

local function sampleCameraInput()
    local x = input.getAxisValue(input.CONTROLLER_AXIS.LookLeftRight)
    local y = input.getAxisValue(input.CONTROLLER_AXIS.LookUpDown)

    -- This doesn't work for gamepads, but does for mice.

    -- Mouse movement has already been accumulated by the engine for this
    -- frame. Normalize it and combine it with controller/keyboard actions.
    local mouseX = input.getMouseMoveX() or 0
    local mouseY = input.getMouseMoveY() or 0
    local mouseMagnitude = math.sqrt(mouseX * mouseX + mouseY * mouseY)
    if mouseMagnitude >= MOUSE_DEADZONE then
        x = x + mouseX / mouseMagnitude
        y = y + mouseY / mouseMagnitude
    end

    return applyDeadzone(x), applyDeadzone(y)
end

function CameraControl.new()
    return setmetatable({
        x = 0,
        y = 0,
        held = false,
        engaged = false,
        lastTime = nil,
    }, CameraControl)
end

function CameraControl:reset()
    self.x = 0
    self.y = 0
    self.held = false
    self.engaged = false
    self.lastTime = nil
end

--- Feed the tracker once per player onFrame.
---@param now number core.getRealTime()
---@return number|nil directionYaw normalized right-positive direction
---@return number|nil directionPitch normalized down-positive direction
function CameraControl:update(now)
    local dt = clamp(now - (self.lastTime or now), 0, MAX_FRAME_SECONDS)
    self.lastTime = now

    local inputX, inputY = sampleCameraInput()
    local inputMagnitude = math.sqrt(inputX * inputX + inputY * inputY)

    if inputMagnitude > 0 then
        -- Starting a new camera command clears any old accumulated direction.
        if not self.held then
            self.held = true
            self.x = 0
            self.y = 0
        end

        self.x = self.x + inputX * dt
        self.y = self.y + inputY * dt

        local magnitude = math.sqrt(self.x * self.x + self.y * self.y)
        if magnitude >= (self.engaged and REPEAT_ENGAGE_SECONDS or ENGAGE_SECONDS) then
            self.engaged = true
            local dx, dy = self.x / magnitude, self.y / magnitude
            self.x, self.y = 0, 0
            return dx, dy
        end
    else
        -- One intentional command selects one target. The player must release
        -- camera input before another camera-selected target is chosen.
        self.held = false
        self.engaged = false

        local decay = math.pow(0.5, dt / DECAY_HALF_LIFE)
        self.x = self.x * decay
        self.y = self.y * decay
    end

    return nil
end

return {
    new = CameraControl.new,
}
