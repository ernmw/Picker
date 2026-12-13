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
local keytrack   = require("scripts.Picker.keytrack")
local radians           = require("scripts.Picker.radians")
local targets           = require("scripts.Picker.targets")
local carousel = require("scripts.Picker.carousel")
local MOD_NAME   = require("scripts.Picker.ns")
local input      = require("openmw.input")
local interfaces = require("openmw.interfaces")
local camera     = require("openmw.camera")
local core       = require("openmw.core")
local pself      = require("openmw.self")
local util       = require("openmw.util")
local types      = require("openmw.types")
local nearby     = require("openmw.nearby")
local controlsInterface   = interfaces.Controls
local cameraInterface = interfaces.Camera
local uiInterface = interfaces.UI

local SOUND_VOLUME = 1

--- helpers

local function getSoundFilePath(file)
    return "Sound\\" .. MOD_NAME .. "\\" .. file
end

local function playSound(file)
    core.sound.playSoundFile3d(getSoundFilePath(file), pself, {
        volume = SOUND_VOLUME * settings.gameplay.volume,
    })
end

local function clearControls()
    pself.controls.sideMovement = 0
    pself.controls.movement = 0
    pself.controls.yawChange = 0
    pself.controls.pitchChange = 0
    pself.controls.run = false
end

local function resetCamera()
    camera.setYaw(pself.rotation:getYaw())
    camera.setPitch(pself.rotation:getPitch())
end

local function getRecord(entity)
    return entity.type.records[entity.recordId]
end

local function inBox(position, box)
    local normalized = box.transform:inverse():apply(position)
    return math.abs(normalized.x) <= 1
        and math.abs(normalized.y) <= 1
        and math.abs(normalized.z) <= 1
end

local function inWorldSpace(entity)
    return (entity ~= nil) and entity:isValid() and entity.enabled and (entity.parentContainer == nil) and
        pself.cell:isInSameSpace(entity)
end

local function isActor(entity)
    return entity.type == types.Actor or entity.type == types.NPC or entity.type == types.Creature
end

local function lerpVector3(a, b, t)
    return a + (b - a) * t
end

-- boundingBoxSizeCache is used to damp bounding box size changes.
local boundingBoxSizeCache = {}

local function lockOnPosition(entity)
    local pos = entity:getBoundingBox().center
    if isActor(entity) then
        local sizes = entity:getBoundingBox().halfSize
        local lastSizes = boundingBoxSizeCache[entity.id] or sizes
        local dampedSize = lerpVector3(sizes, lastSizes, 0.9)
        boundingBoxSizeCache[entity.id] = dampedSize
        -- if the actor is tall, offset so we are hopefully looking at their face.
        local zRatio = util.clamp(dampedSize.z / math.max(dampedSize.x, dampedSize.y), 0, 2) / 2
        pos = pos + entity.rotation:apply(util.vector3(0, 0, (dampedSize.z) * zRatio * 0.7))
    end
    return pos
end

local function getReach()
    -- magnitude of telekinesis is in feet
    -- need "Constants::UnitsPerFoot" =  21.33333333f
    -- normal reach is gmst: iMaxActivateDist, which is in game units
    local dist = core.getGMST("iMaxActivateDist")
    local telekinesisEffect = types.Actor.activeEffects(pself):getEffect(core.magic.EFFECT_TYPE.Telekinesis)
    if telekinesisEffect ~= nil then
        dist = dist + telekinesisEffect.magnitude * 21.33333333
    end
    return dist
end

local function getDistance(playerHead, entity)
    -- dist is a little closer because activation distance should be based
    -- on the closest face of the box, not on the center of the box.
    -- just fudge it by taking max of x,y,z box halfsize.
    local boxSize = entity:getBoundingBox().halfSize
    return (playerHead - entity:getBoundingBox().center):length() -
        math.max(boxSize.x, boxSize.y, boxSize.z)
end

local function hasLOS(playerHead, entity)
    local box = entity:getBoundingBox()

    if inBox(playerHead, box) then
        return true
    end

    -- items clip into tables and weapon racks, so instead of casting from the
    -- center of the entity, cast from near the surface of the box facing the
    -- playerHead. this is needed so items on racks don't collide with the wall meshes.
    local fudgeFactor = math.min(30, (playerHead - box.center):length() / 2)
    local startPosition = box.center + (((playerHead - box.center)):normalize() * fudgeFactor)

    local ignoreList = { entity }
    for _ = 1, 10 do
        local castResult = nearby.castRay(startPosition, playerHead, {
            collisionType = nearby.COLLISION_TYPE.Default,
            ignore = ignoreList
        })
        if castResult.hit == false then
            return false
        end
        if (castResult.hitObject ~= nil) and (castResult.hitObject.id == pself.id) then
            return true
        end
        -- if the thing we hit is intersecting with the target, then skip it and try again.
        if (castResult.hitPos ~= nil) and inBox(castResult.hitPos, box) then
            if castResult.hitObject ~= nil then
                table.insert(ignoreList, castResult.hitObject)
            end
            -- also advance the start position (in the case of world or heightmap)
            startPosition = castResult.hitPos
        else
            return false
        end
    end
    return false
end

--- camera aiming

-- Why this is written the way it is:
-- The camera follows pself.rotation, and the player's rotation is changed by a
-- global script (teleport), so pself.rotation lags behind what we asked for
-- by a frame or more. If we aim by reading pself.rotation every frame, we
-- keep re-aiming from stale data and the camera stutters. Instead we keep our
-- own aim (aimYaw/aimPitch), ease it with real time, and only *send* it to
-- the player. We never read pself.rotation back while aiming, and we don't
-- touch the camera's yaw/pitch directly, since the camera tracks the player.
local AIM_RATE = 20      -- higher is snappier. about 0.3 per frame at 60fps.
local AIM_EPSILON = 1e-3 -- radians. close enough to snap to the target.
local SEND_EPSILON = 1e-4

local aimYaw = 0
local aimPitch = 0
local sentYaw = 0
local sentPitch = 0
local lastAimTime = nil

local function sendAim()
    sentYaw = aimYaw
    sentPitch = aimPitch
    local trans = util.transform
    core.sendGlobalEvent(MOD_NAME .. "onRotate", {
        object = pself,
        rotation = trans.rotateZ(aimYaw) * trans.rotateX(aimPitch)
    })
end

-- flushAim makes sure the player's real rotation matches our aim.
local function flushAim()
    if (math.abs(radians.subtract(sentYaw, aimYaw)) > 0)
        or (math.abs(radians.subtract(sentPitch, aimPitch)) > 0) then
        sendAim()
    end
end

local function resetAim()
    aimYaw = pself.rotation:getYaw()
    aimPitch = pself.rotation:getPitch()
    sentYaw = aimYaw
    sentPitch = aimPitch
    lastAimTime = core.getRealTime()
end

-- aimOrigin is where the view ray starts: the camera itself. In third person
-- that is well behind and above the player's head, so aiming from anywhere
-- else puts the crosshair off the target.
local function aimOrigin()
    return camera.getPosition()
end

local function look(worldVector)
    -- This works during pause, since the global script teleports the player.
    local nowTime = core.getRealTime()
    local dt = util.clamp(nowTime - (lastAimTime or nowTime), 0, 0.1)
    lastAimTime = nowTime

    local origin = aimOrigin()

    -- safety for when we're too close
    if (util.vector2(pself.position.x, pself.position.y) - util.vector2(worldVector.x, worldVector.y)):length2() < 200 then
        -- we don't move the camera for something this close, so it's as
        -- settled as it's going to get.
        return true
    end

    local direction = (worldVector - origin):normalize()
    local targetYaw = util.normalizeAngle(math.atan2(direction.x, direction.y))
    local targetPitch = util.clamp(-math.asin(direction.z), -1.5, 1.5)

    local yawDiff = radians.subtract(aimYaw, targetYaw)
    local pitchDiff = radians.subtract(aimPitch, targetPitch)

    if math.abs(yawDiff) < AIM_EPSILON and math.abs(pitchDiff) < AIM_EPSILON then
        -- settled. land exactly on the target and stop fussing with it.
        aimYaw = targetYaw
        aimPitch = targetPitch
    else
        local alpha = 1 - math.exp(-AIM_RATE * dt)
        aimYaw = util.normalizeAngle(aimYaw + yawDiff * alpha)
        aimPitch = util.normalizeAngle(aimPitch + pitchDiff * alpha)
    end

    -- the player's rotation (and so the camera) follows when it has
    -- meaningfully changed.
    if math.abs(radians.subtract(sentYaw, aimYaw)) > SEND_EPSILON
        or math.abs(radians.subtract(sentPitch, aimPitch)) > SEND_EPSILON
        or (aimYaw == targetYaw and aimPitch == targetPitch) then
        flushAim()
    end

    -- true once we've landed exactly on the target.
    return aimYaw == targetYaw and aimPitch == targetPitch
end

local CAUGHT_UP_EPSILON = 3e-3 -- radians
local SETTLE_TIMEOUT = 0.4     -- seconds. don't wait forever for the player to catch up.

-- cameraCaughtUp is true once the player's real rotation (which the camera
-- follows) has arrived at our aim. Until then, the focus ray is still sweeping.
local function cameraCaughtUp()
    return math.abs(radians.subtract(pself.rotation:getYaw(), aimYaw)) < CAUGHT_UP_EPSILON
        and math.abs(radians.subtract(pself.rotation:getPitch(), aimPitch)) < CAUGHT_UP_EPSILON
end

--- input

-- The activate button is a trigger (see register_triggers.lua).
-- These are only used for moving the selection around.
local keys = {
    forward = keytrack.NewKey("forward", function(dt)
        return input.getRangeActionValue("MoveForward")
    end),
    backward = keytrack.NewKey("backward", function(dt)
        return input.getRangeActionValue("MoveBackward")
    end),
    left = keytrack.NewKey("left", function(dt)
        return input.getRangeActionValue("MoveLeft")
    end),
    right = keytrack.NewKey("right", function(dt)
        return input.getRangeActionValue("MoveRight")
    end),
}

--- targeting

local function canAct()
    return uiInterface.getMode() == nil
        and types.Actor.canMove(pself)
        and types.Player.getControlSwitch(pself, types.Player.CONTROL_SWITCH.Controls)
        and types.Player.getControlSwitch(pself, types.Player.CONTROL_SWITCH.Looking)
end

-- getFocusedActivatable returns the object under the crosshair, if it's
-- something the player could normally activate. This is the same check
-- HUDHider uses to decide whether to show the crosshair.
local function getFocusedActivatable()
    local ray = camera.getFocusRay()
    local object = ray.hitObject
    if (object == nil) or (object.type == types.Static) then
        return nil
    end
    return object
end

-- triggerVanillaActivate presses the vanilla Activate button for the player.
local function triggerVanillaActivate(object)
    settings.debugPrint("Activating focused %s", tostring(object.recordId))
    core.sendGlobalEvent(MOD_NAME .. "onActivate", {
        entity = object,
        player = pself,
    })
end

-- buildSelection returns the actor and non-actor target collections, or nil
-- if there is nothing to select.
local function buildSelection()
    local playerHead = pself:getBoundingBox().center + util.vector3(0, 0, 0.9 * (pself:getBoundingBox().halfSize.z))
    local reach = getReach()

    local function commonFilter(e)
        if e:isValid() == false or e.enabled == false then
            return false
        end
        if e.id == pself.id then
            return false
        end
        local record = getRecord(e)
        if record == nil or record.name == nil or record.name == "" then
            -- only instances with names can be targeted
            return false
        end
        if getDistance(playerHead, e) > reach then
            return false
        end
        return true
    end

    local others = {}
    for _, list in ipairs({ nearby.activators, nearby.actors, nearby.items, nearby.doors, nearby.containers }) do
        for _, e in ipairs(list) do
            table.insert(others, e)
        end
    end
    others = targets.TargetCollection:new(others, function(e)
        if not commonFilter(e) then
            return false
        end
        -- only dead actors allowed here; living ones are in the other list.
        if isActor(e) and (types.Actor.isDead(e) == false) then
            return false
        end
        -- ignore picked plants
        if types.Container.objectIsInstance(e) then
            local containerRecord = types.Container.record(e)
            local inventory = types.Container.inventory(e)
            if inventory:isResolved() and containerRecord.isOrganic then
                if #inventory:getAll() == 0 then
                    return false
                end
            end
        end
        return hasLOS(playerHead, e)
    end)

    -- start on whichever list has the thing closest to the crosshair.
    local otherFirst = others:current()
    if otherFirst == nil then
        return nil
    end
    return {
        others = others,
        currentTarget = otherFirst,
    }
end

--- select menu

local inPicker = false
local currentTarget = nil
local others = nil
local initialCameraMode = nil
-- blocked is the set (by object id) of targets that have something else in
-- front of them. They're grayed out and can't be activated from the picker.
local blocked = {}
-- verifiedTarget is the last target we checked for being blocked.
local verifiedTarget = nil
-- lastDirection is which way we last moved through the list (1 or -1).
local lastDirection = 1
-- settledSince is when the camera landed on the current target (real time).
local settledSince = nil

local function enterPicker()
    local selection = buildSelection()
    if selection == nil then
        settings.debugPrint("Nothing in range to select.")
        playSound("cancel.mp3")
        return
    end

    settings.debugPrint("Entering Picker... ")
    inPicker = true
    others = selection.others
    currentTarget = selection.currentTarget

    blocked = {}
    verifiedTarget = nil
    lastDirection = 1
    settledSince = nil

    carousel.open(others.gameObjects, others.currentIdx, {
        count = settings.gameplay.carouselCount,
        vertical = settings.gameplay.carouselOrientation == "vertical",
        defaultLocation = settings.gameplay.carouselLocation == "default",
        backgroundOpacity = settings.gameplay.carouselBackgroundOpacity,
    })
    carousel.setBlocked(blocked)

    clearControls()
    controlsInterface.overrideMovementControls(true)
    controlsInterface.overrideCombatControls(true)
    --controlsInterface.overrideUiControls(true)
    cameraInterface.disableModeControl(MOD_NAME)

    initialCameraMode = camera.getMode()
    if settings.gameplay.force1stperson then
        camera.setMode(camera.MODE.FirstPerson, true)
    end
    resetCamera()
    resetAim()

    core.sendGlobalEvent(MOD_NAME .. "onPause")

    uiInterface.setHudVisibility(true)

    -- sfx
    playSound("breath_in.mp3")
    if core.sound.isSoundFilePlaying(getSoundFilePath("wind.mp3"), pself) ~= true then
        core.sound.playSoundFile3d(getSoundFilePath("wind.mp3"), pself, {
            volume = 0.2 * settings.gameplay.volume,
            loop = true,
        })
    end
end

local function exitPicker()
    carousel.close()

    core.sound.stopSoundFile3d(getSoundFilePath("wind.mp3"), pself)

    if not inPicker then
        return
    end
    settings.debugPrint("Exiting Picker... ")
    inPicker = false

    -- make the player really face where the camera is.
    flushAim()

    core.sendGlobalEvent(MOD_NAME .. "onUnpause")
    boundingBoxSizeCache = {}

    --controlsInterface.overrideUiControls(false)
    controlsInterface.overrideCombatControls(false)
    controlsInterface.overrideMovementControls(false)
    cameraInterface.enableModeControl(MOD_NAME)

    clearControls()
    -- not resetCamera(): pself.rotation may not have caught up with the
    -- rotation we just flushed, and that would snap the view backwards.
    camera.setYaw(aimYaw)
    camera.setPitch(aimPitch)
    if initialCameraMode ~= nil then
        camera.setMode(initialCameraMode, true)
    end

    currentTarget = nil
    others = nil
    blocked = {}
    verifiedTarget = nil
    settledSince = nil
end

local function onActivate()
    if settings.admin.disable then
        return
    end
    if not pself.type.getControlSwitch(pself, pself.type.CONTROL_SWITCH.Controls) then
        return
    end
    if not pself.type.getControlSwitch(pself, pself.type.CONTROL_SWITCH.Looking) then
        return
    end
    if inPicker then
        if currentTarget == nil or not inWorldSpace(currentTarget) then
            playSound("cancel.mp3")
            exitPicker()
            return
        end
        -- Something in front of the selected thing can't be activated from
        -- here. Activating it as well would activate both.
        if blocked[currentTarget.id] then
            playSound("cancel.mp3")
            return
        end
        local focused = getFocusedActivatable()
        if focused ~= nil and focused.id ~= currentTarget.id then
            settings.debugPrint("%s is blocked by %s", tostring(currentTarget.recordId), tostring(focused.recordId))
            playSound("cancel.mp3")
            return
        end
        -- activate the selected thing and leave the menu.
        settings.debugPrint("Activating selected %s", tostring(currentTarget.recordId))
        flushAim()
        core.sendGlobalEvent(MOD_NAME .. "onActivate", {
            entity = currentTarget,
            player = pself,
        })
        exitPicker()
        return
    end
    if not canAct() then
        return
    end
    local focused = getFocusedActivatable()
    if not focused then
        enterPicker()
    end
end

---@param new table entity
---@param direction number
local function newTarget(new, direction)
    if (new ~= nil) and (new ~= currentTarget) then
        uiInterface.setHudVisibility(true)
        settings.debugPrint("Looking at %s (%s)", tostring(new.recordId), tostring(new.id))
        currentTarget = new
        if direction == 1 or direction == -1 then
            lastDirection = direction
        end
        settledSince = nil
        if others == nil then
            error("others is nil")
        end
        carousel.select(others.gameObjects, others.currentIdx, direction)
        playSound("ping.mp3")
    end
end

-- cycle moves through the list in the given direction, skipping anything that
-- is blocked. Returns nil if there is nothing to move to.
---@param direction number 1 for next, -1 for previous
local function cycle(direction)
    for _ = 1, #others.gameObjects do
        local candidate
        if direction > 0 then
            candidate = others:next()
        else
            candidate = others:previous()
        end
        if candidate == nil then
            return nil
        end
        if not blocked[candidate.id] then
            return candidate
        end
    end
    return nil
end

-- verifyTarget runs once the camera has finished settling on the current
-- target. If something else is under the crosshair, then it's in front of the
-- target and would be activated along with it. Gray the target out and keep
-- moving the way we were going.
local function verifyTarget()
    if settledSince == nil or currentTarget == nil or currentTarget == verifiedTarget then
        return
    end
    if not cameraCaughtUp() and (core.getRealTime() - settledSince) < SETTLE_TIMEOUT then
        return
    end
    verifiedTarget = currentTarget

    local focused = getFocusedActivatable()
    if focused == nil or focused.id == currentTarget.id then
        return
    end

    settings.debugPrint("%s is blocked by %s", tostring(currentTarget.recordId), tostring(focused.recordId))
    blocked[currentTarget.id] = true
    carousel.setBlocked(blocked)

    local replacement = cycle(lastDirection)
    if replacement == nil then
        settings.debugPrint("Everything is blocked.")
        playSound("cancel.mp3")
        exitPicker()
        return
    end
    newTarget(replacement, lastDirection)
end

local function onFrame(dt)
    if not inPicker then
        return
    end

    for _, k in pairs(keys) do
        k:update(dt)
    end

    -- Any UI mode (or loss of control) cancels the menu.
    if (uiInterface.getMode() ~= nil)
        or (not types.Player.getControlSwitch(pself, types.Player.CONTROL_SWITCH.Controls)) then
        settings.debugPrint("ui up or control loss, dropping out")
        exitPicker()
        return
    end

    if others == nil then
        settings.debugPrint("others nil, dropping out")
        exitPicker()
        return
    end

    -- cycle targets
    if keys.forward.rise then
        newTarget(cycle(-1), -1)
    elseif keys.backward.rise then
        newTarget(cycle(1), 1)
    elseif keys.left.rise then
        newTarget(cycle(-1), -1)
    elseif keys.right.rise then
        newTarget(cycle(1), 1)
    elseif inWorldSpace(currentTarget) == false then
        local replacement = cycle(1)
        if replacement ~= nil then
            newTarget(replacement, 1)
        end
    end

    if inWorldSpace(currentTarget) == false then
        -- we have no valid targets at all.
        settings.debugPrint("No valid targets left.")
        playSound("cancel.mp3")
        exitPicker()
        return
    end

    carousel.onFrame(dt)

    -- point the camera at the active target.
    if look(lockOnPosition(currentTarget)) then
        settledSince = settledSince or core.getRealTime()
    else
        settledSince = nil
    end

    -- once it's there, make sure nothing is in the way.
    verifyTarget()
end

local function UiModeChanged(data)
    if (data.newMode ~= nil) and (data.oldMode == nil) then
        exitPicker()
    end
end

local function resetPause()
    -- the world might have been saved while we had it paused.
    core.sendGlobalEvent(MOD_NAME .. "onUnpause")
end

return {
    interfaceName = MOD_NAME,
    interface = {
        onActivate = onActivate
    },
    eventHandlers = {
        UiModeChanged = UiModeChanged,
    },
    engineHandlers = {
        onFrame = onFrame,
        onInit = resetPause,
        onLoad = resetPause,
    },
}
