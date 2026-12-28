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
local cameraControlModule = require("scripts.Picker.camera_control")
local carousel = require("scripts.Picker.carousel")
local MOD_NAME   = require("scripts.Picker.ns")
local input      = require("openmw.input")
local interfaces = require("openmw.interfaces")
local camera     = require("openmw.camera")
local core       = require("openmw.core")
local pself      = require("openmw.self")
local util       = require("openmw.util")
local types      = require("openmw.types")
local async       = require("openmw.async")
local nearby     = require("openmw.nearby")
local controlsInterface   = interfaces.Controls
local cameraInterface = interfaces.Camera
local uiInterface       = interfaces.UI

local SOUND_VOLUME = 1


local validTypes = {
    [types.Item] = true,
    [types.Activator] = true,
    [types.Container] = true,
    [types.Door] = true,
}

local function validTypeOfObject(object)
    for t, _ in pairs(validTypes) do
        if t.objectIsInstance(object) then
            return true
        end
    end
    return false
end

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

local function look(worldVector, origin)
    -- This works during pause, since the global script teleports the player.
    local nowTime = core.getRealTime()
    local dt = util.clamp(nowTime - (lastAimTime or nowTime), 0, 0.1)
    lastAimTime = nowTime

    origin = origin or aimOrigin()

    -- safety for when we're too close
    if (util.vector2(pself.position.x, pself.position.y) - util.vector2(worldVector.x, worldVector.y)):length2() < 130 then
        return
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
        settings.debugPrint("Camera moving")
    end

    -- the player's rotation (and so the camera) follows when it has
    -- meaningfully changed.
    if math.abs(radians.subtract(sentYaw, aimYaw)) > SEND_EPSILON
        or math.abs(radians.subtract(sentPitch, aimPitch)) > SEND_EPSILON
        or (aimYaw == targetYaw and aimPitch == targetPitch) then
        flushAim()
    end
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

--- this is for pre-0.52
local function castFocusRay()
    local from = camera.getPosition()
    local direction = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
    local distance = getReach() + camera.getThirdPersonDistance()

    local to = from + direction * (distance / direction:length())
    return nearby.castRenderingRay(from, to, { ignore = pself })
end

-- getFocusedActivatable returns the object under the crosshair, if it's
-- something the player could normally activate. This is the same check
-- HUDHider uses to decide whether to show the crosshair.
local function getFocusedActivatable()
    local object = nil
    --- this works ok
    if camera.getFocusRay then
        --- use 0.52 built-in if available.
        local ray = camera.getFocusRay()
        object = ray.hitObject
    else
        object = castFocusRay().hitObject
    end

    if (object == nil) or (object.type == types.Static) then
        return nil
    end
    return object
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
        if not validTypeOfObject(e) then
            return false
        end
        if getDistance(playerHead, e) > reach then
            return false
        end
        return true
    end

    local selectableTypes = { nearby.activators, nearby.items }
    if settings.gameplay.showcontainers then
        table.insert(selectableTypes, nearby.containers)
    end
    if settings.gameplay.showdoors then
        table.insert(selectableTypes, nearby.doors)
    end

    local others = {}
    for _, list in ipairs(selectableTypes) do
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
local cameraControl = cameraControlModule.new()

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
    cameraControl:reset()

    carousel.open(others.gameObjects, others.currentIdx, {
        count = math.min(settings.gameplay.carouselCount, #(others.gameObjects)),
        vertical = settings.gameplay.carouselOrientation == "vertical",
        defaultLocation = settings.gameplay.carouselLocation == "default",
        backgroundOpacity = settings.gameplay.carouselBackgroundOpacity,
    })

    clearControls()
    controlsInterface.overrideMovementControls(true)
    controlsInterface.overrideCombatControls(true)
    controlsInterface.overrideUiControls(true)
    cameraInterface.disableModeControl(MOD_NAME)

    initialCameraMode = camera.getMode()
    if settings.gameplay.force1stperson then
        camera.setMode(camera.MODE.FirstPerson, true)
    end
    resetCamera()
    resetAim()

    core.sendGlobalEvent(MOD_NAME .. "onPause")

    -- sfx
    playSound("breath_in.mp3")
    if core.sound.isSoundFilePlaying(getSoundFilePath("wind.mp3"), pself) ~= true then
        core.sound.playSoundFile3d(getSoundFilePath("wind.mp3"), pself, {
            volume = 0.2 * settings.gameplay.volume,
            loop = true,
        })
    end
    core.sendGlobalEvent(MOD_NAME .. "onAllowActivations", {player=pself,allow=false})
end

local function exitPicker(pickedItem)
    carousel.close()

    core.sound.stopSoundFile3d(getSoundFilePath("wind.mp3"), pself)

    if not inPicker then
        return
    end
    settings.debugPrint("Exiting Picker... ")
    inPicker = false
    cameraControl:reset()

    -- make the player really face where the camera is.
    flushAim()

    core.sendGlobalEvent(MOD_NAME .. "onUnpause")
    boundingBoxSizeCache = {}

    controlsInterface.overrideCombatControls(false)
    controlsInterface.overrideMovementControls(false)
    controlsInterface.overrideUiControls(false)
    cameraInterface.enableModeControl(MOD_NAME)

    clearControls()
    -- not resetCamera(): pself.rotation may not have caught up with the
    -- rotation we just flushed, and that would snap the view backwards.
    camera.setYaw(aimYaw)
    camera.setPitch(aimPitch)
    if initialCameraMode ~= nil then
        camera.setMode(initialCameraMode, true)
    end

    async:newUnsavableSimulationTimer(0, function()
        camera.setYaw(aimYaw)
        camera.setPitch(aimPitch)
        sendAim() -- again to override controller script changes
        -- will wobble slightly for 1 frame due to rotation
    end)

    currentTarget = nil
    others = nil

    if pickedItem == nil then
        core.sendGlobalEvent(MOD_NAME .. "onAllowActivations", {player=pself,allow=true})
    end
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
        -- activate the selected thing and leave the menu.
        if currentTarget and inWorldSpace(currentTarget) then
            settings.debugPrint("Activating selected %s", tostring(currentTarget.recordId))
            flushAim()
            core.sendGlobalEvent(MOD_NAME .. "onActivate", {
                entity = currentTarget,
                player = pself,
            })
            exitPicker(currentTarget)
        else
            playSound("cancel.mp3")
            exitPicker()
        end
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
        settings.debugPrint("Looking at %s (%s)", tostring(new.recordId), tostring(new.id))
        currentTarget = new
        if others == nil then
            error("others is nil")
        end
        carousel.select(others.gameObjects, others.currentIdx, direction)
        playSound("ping.mp3")
    end
end

local SWING_CONE_COS = 0.5 -- targets must be within 60 degrees of the swing

-- findInDirection finds the target closest to the current one, in the
-- direction the camera was swung, and makes it the current item of `others`.
-- Returns it, or nil if there is nothing that way.
local function findInDirection(swingYaw, swingPitch, origin)
    if others == nil then
        error("others is nil")
        return
    end
    if currentTarget == nil then
        error("currentTarget is nil")
        return
    end

    origin = origin or aimOrigin()
    local function anglesTo(position)
        local direction = (position - origin):normalize()
        return util.normalizeAngle(math.atan2(direction.x, direction.y)),
            util.clamp(-math.asin(direction.z), -1.5, 1.5)
    end

    -- the camera was resting on the current target, so measure from there.
    local fromYaw, fromPitch = anglesTo(lockOnPosition(currentTarget))
    -- yaw gets shorter the further up or down you look.
    local yawScale = math.cos(fromPitch)

    local swingX = swingYaw * yawScale
    local swingLength = math.sqrt(swingX * swingX + swingPitch * swingPitch)
    if swingLength == 0 then
        return nil
    end
    swingX = swingX / swingLength
    local swingY = swingPitch / swingLength

    local candidates = {}
    for _, entity in ipairs(others.gameObjects) do
        if entity.id ~= currentTarget.id and inWorldSpace(entity) then
            local yaw, pitch = anglesTo(lockOnPosition(entity))
            local dx = radians.subtract(fromYaw, yaw) * yawScale
            local dy = radians.subtract(fromPitch, pitch)
            local distance = math.sqrt(dx * dx + dy * dy)
            -- things at the same angle (stacked along our line of sight)
            -- aren't in any direction.
            if distance > 1e-4 then
                local alignment = (dx * swingX + dy * swingY) / distance
                if alignment >= SWING_CONE_COS then
                    table.insert(candidates, {
                        entity = entity,
                        -- near and straight ahead beats near and off to the side.
                        score = distance * (1 + 2 * (1 - alignment)),
                    })
                end
            end
        end
    end
    table.sort(candidates, function(a, b) return a.score < b.score end)

    local function indexOf(entity)
        for i, e in ipairs(others.gameObjects) do
            if e.id == entity.id then
                return i
            end
        end
        return nil
    end

    for _, candidate in ipairs(candidates) do
        local idx = indexOf(candidate.entity)
        if idx ~= nil then
            others.currentIdx = idx
            -- current() re-checks the filters, and drops it if it's gone bad.
            local chosen = others:current()
            if chosen ~= nil and chosen.id == candidate.entity.id then
                return chosen
            end
        end
    end

    -- nothing worked out. put the cursor back where it was.
    local idx = indexOf(currentTarget)
    if idx ~= nil then
        others.currentIdx = idx
    end
    return nil
end

local function onFrame(_)
    if not inPicker then
        return
    end

    -- Use real time rather than onFrame's dt: dt is commonly zero while the
    -- picker has paused the world.
    local dt = core.getRealFrameDuration()

    for _, k in pairs(keys) do
        k:update(dt)
    end

    local directionYaw, directionPitch = cameraControl:update(core.getRealTime())

    -- Any UI mode (or loss of control) cancels the menu.
    if (not types.Player.getControlSwitch(pself, types.Player.CONTROL_SWITCH.Controls)) then
        settings.debugPrint("control loss, dropping out")
        exitPicker()
        return
    end

    if others == nil then
        settings.debugPrint("others nil, dropping out")
        exitPicker()
        return
    end

    if settings.gameplay.moveBehavior == "cycle" then
        -- cycle targets
        if keys.forward.rise or keys.forward.pulse then
            newTarget(others:previous(), -1)
        elseif keys.backward.rise or keys.backward.pulse then
            newTarget(others:next(), 1)
        elseif keys.left.rise or keys.left.pulse then
            newTarget(others:previous(), -1)
        elseif keys.right.rise or keys.right.pulse then
            newTarget(others:next(), 1)
        elseif inWorldSpace(currentTarget) == false then
            local replacement = others:next()
            if replacement ~= nil then
                newTarget(replacement, 1)
            end
        end
    elseif settings.gameplay.moveBehavior == "stop" then
        if keys.forward.rise then
            exitPicker()
            return
        elseif keys.backward.rise then
            exitPicker()
            return
        elseif keys.left.rise then
            exitPicker()
            return
        elseif keys.right.rise then
            exitPicker()
            return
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

    -- Take one camera-position snapshot for both aiming and directional
    -- target selection. look() sends a player rotation, which can move the
    -- third-person camera before findInDirection() runs. Sampling the origin
    -- again after that rotation mixes two different camera positions and makes
    -- the first directional swing appear to jump.
    local origin = aimOrigin()

    -- point the camera at the active target.
    look(lockOnPosition(currentTarget), origin)

    -- Has the player deliberately moved the camera?
    if (settings.gameplay.cameraBehavior ~= "ignore") and (directionYaw ~= nil) then
        if settings.gameplay.cameraBehavior == "stop" then
            settings.debugPrint("player used camera control")
            exitPicker()
            return
        end
        local found = findInDirection(directionYaw, directionPitch, origin)
        if found ~= nil then
            settings.debugPrint("camera input (%.2f, %.2f); selecting %s", directionYaw, directionPitch, tostring(found.recordId))
            newTarget(found, nil)
        else
            settings.debugPrint("camera input (%.2f, %.2f); nothing in that direction", directionYaw, directionPitch)
        end
    end
end

local function UiModeChanged(data)
    if (data.newMode ~= nil) and (data.oldMode == nil) then
        if inPicker then
            settings.debugPrint("ui mode change: "..tostring(data.newMode))
            exitPicker()
        end
    end
end

input.registerTriggerHandler("Inventory", async:callback(function()
    if inPicker then
        settings.debugPrint("interrupting Inventory handler")
        exitPicker()
        --- override further handlers for this trigger by returning false
        return false
    end
end))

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
