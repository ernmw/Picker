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
local keytrack   = require("scripts.SelectMenu.keytrack")
local radians    = require("scripts.SelectMenu.radians")
local targets    = require("scripts.SelectMenu.targets")
local MOD_NAME   = require("scripts.SelectMenu.ns")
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
        volume = SOUND_VOLUME,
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

local function targetAngles(worldVector, t)
    -- This swings the viewport toward worldVector
    if t == nil then
        t = 1
    end

    local currentYaw = pself.rotation:getYaw()
    local currentPitch = pself.rotation:getPitch()

    -- safety for when we're too close
    if (util.vector2(pself.position.x, pself.position.y) - util.vector2(worldVector.x, worldVector.y)):length2() < 200 then
        return {
            yaw = currentYaw,
            pitch = currentPitch,
        }
    end

    local direction = (worldVector - camera.getPosition()):normalize()
    local targetYaw = util.normalizeAngle(math.atan2(direction.x, direction.y))
    local targetPitch = util.normalizeAngle(-math.asin(direction.z))

    return {
        yaw = radians.lerpAngle(currentYaw, targetYaw, t),
        pitch = radians.lerpAngle(currentPitch, targetPitch, t),
    }
end

local function look(worldVector, t)
    -- This works during pause, since the global script teleports the player.
    local angles = targetAngles(worldVector, t)

    if radians.anglesAlmostEqual(pself.rotation:getYaw(), angles.yaw) and radians.anglesAlmostEqual(pself.rotation:getPitch(), angles.pitch) then
        return
    end

    -- Actually rotate the player so they are facing that direction.
    -- This will also change the camera to match.
    local trans = util.transform
    core.sendGlobalEvent(MOD_NAME .. "onRotate", {
        object = pself,
        rotation = trans.rotateZ(angles.yaw) * trans.rotateX(angles.pitch)
    })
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

    local actors = targets.TargetCollection:new(nearby.actors, function(e)
        if not commonFilter(e) then
            return false
        end
        if types.Actor.isDead(e) then
            return false
        end
        return hasLOS(playerHead, e)
    end)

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
    local actorFirst = actors:current()
    local otherFirst = others:current()
    if actorFirst == nil and otherFirst == nil then
        return nil
    end
    local selectingActors = (otherFirst == nil) or ((actorFirst ~= nil) and (actors.bestWeight > others.bestWeight))
    return {
        actors = actors,
        others = others,
        selectingActors = selectingActors,
        currentTarget = selectingActors and actorFirst or otherFirst,
    }
end

--- select menu

local inSelectMenu = false
local currentTarget = nil
local actors = nil
local others = nil
local selectingActors = false
local initialCameraMode = nil

local function enterSelectMenu()
    local selection = buildSelection()
    if selection == nil then
        settings.debugPrint("Nothing in range to select.")
        playSound("cancel.mp3")
        return
    end

    settings.debugPrint("Entering SelectMenu... ")
    inSelectMenu = true
    actors = selection.actors
    others = selection.others
    selectingActors = selection.selectingActors
    currentTarget = selection.currentTarget

    clearControls()
    controlsInterface.overrideMovementControls(true)
    controlsInterface.overrideCombatControls(true)
    controlsInterface.overrideUiControls(true)
    cameraInterface.disableModeControl(MOD_NAME)

    initialCameraMode = camera.getMode()
    camera.setMode(camera.MODE.FirstPerson, true)
    resetCamera()

    core.sendGlobalEvent(MOD_NAME .. "onPause")

    uiInterface.setHudVisibility(true)

    -- sfx
    playSound("breath_in.mp3")
    if core.sound.isSoundFilePlaying(getSoundFilePath("wind.mp3"), pself) ~= true then
        core.sound.playSoundFile3d(getSoundFilePath("wind.mp3"), pself, {
            volume = 0.2,
            loop = true,
        })
    end
end

local function exitSelectMenu()
    core.sound.stopSoundFile3d(getSoundFilePath("wind.mp3"), pself)

    if not inSelectMenu then
        return
    end
    settings.debugPrint("Exiting SelectMenu... ")
    inSelectMenu = false

    core.sendGlobalEvent(MOD_NAME .. "onUnpause")
    boundingBoxSizeCache = {}

    controlsInterface.overrideUiControls(false)
    controlsInterface.overrideCombatControls(false)
    controlsInterface.overrideMovementControls(false)
    cameraInterface.enableModeControl(MOD_NAME)

    clearControls()
    resetCamera()
    if initialCameraMode ~= nil then
        camera.setMode(initialCameraMode, true)
    end

    currentTarget = nil
    actors = nil
    others = nil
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
    if inSelectMenu then
        -- activate the selected thing and leave the menu.
        if currentTarget and inWorldSpace(currentTarget) then
            settings.debugPrint("Activating selected %s", tostring(currentTarget.recordId))
            core.sendGlobalEvent(MOD_NAME .. "onActivate", {
                entity = currentTarget,
                player = pself,
            })
        else
            playSound("cancel.mp3")
        end
        exitSelectMenu()
        return
    end
    if not canAct() then
        return
    end
    local focused = getFocusedActivatable()
    if focused then
        triggerVanillaActivate(focused)
    else
        enterSelectMenu()
    end
end

local function newTarget(new)
    if (new ~= nil) and (new ~= currentTarget) then
        uiInterface.setHudVisibility(true)
        currentTarget = new
        settings.debugPrint("Looking at %s (%s)", tostring(new.recordId), tostring(new.id))
        playSound("ping.mp3")
    end
end

local function onFrame(dt)
    if not inSelectMenu then
        return
    end

    for _, k in pairs(keys) do
        k:update(dt)
    end

    -- Any UI mode (or loss of control) cancels the menu.
    if (uiInterface.getMode() ~= nil)
        or (not types.Player.getControlSwitch(pself, types.Player.CONTROL_SWITCH.Controls)) then
        settings.debugPrint("ui up or control loss, dropping out")
        exitSelectMenu()
        return
    end

    if actors == nil or others == nil then
        settings.debugPrint("actors or others nil, dropping out")
        exitSelectMenu()
        return
    end

    -- up/down cycles actors
    -- left/right cycles everything else
    if keys.forward.rise then
        selectingActors = true
        newTarget(actors:next())
    elseif keys.backward.rise then
        selectingActors = true
        newTarget(actors:previous())
    elseif keys.left.rise then
        selectingActors = false
        newTarget(others:previous())
    elseif keys.right.rise then
        selectingActors = false
        newTarget(others:next())
    elseif inWorldSpace(currentTarget) == false then
        -- our target went away. try the next one in the same list,
        -- then fall back to the other list.
        local first, second = actors, others
        if not selectingActors then
            first, second = others, actors
        end
        local replacement = first:next()
        if replacement ~= nil then
            newTarget(replacement)
        else
            replacement = second:next()
            if replacement ~= nil then
                selectingActors = not selectingActors
                newTarget(replacement)
            end
        end
    end

    if inWorldSpace(currentTarget) == false then
        -- we have no valid targets at all.
        settings.debugPrint("No valid targets left.")
        playSound("cancel.mp3")
        exitSelectMenu()
        return
    end

    -- point the camera at the active target.
    look(lockOnPosition(currentTarget), 0.3)
end

local function UiModeChanged(data)
    if (data.newMode ~= nil) and (data.oldMode == nil) then
        exitSelectMenu()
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
