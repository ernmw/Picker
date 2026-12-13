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
local ui   = require("openmw.ui")
local util = require("openmw.util")
local core = require("openmw.core")
local interfaces   = require("openmw.interfaces")
local ownership    = interfaces.PickerOwnership

-- A list carousel that shows the targets in range.
--
-- The selected item is drawn at full contrast inside a box. The other items
-- are dimmer. When the selection changes, the items slide past the box, the
-- box resizes to fit the new name, and the contrast cross-fades.
--
-- Usage:
--   carousel.open(items, index, { count = 5, vertical = true })
--   carousel.select(items, newIndex, +1)   -- +1 = next, -1 = previous
--   carousel.onFrame(dt)                   -- every frame, even when paused
--   carousel.close()
--
-- `items` is an array of GameObjects in display order, `index` is 1-based.

local v2 = util.vector2

--- tunables

local LAYER = "Notification"
local BASE_TEXT_SIZE = 18
local PADDING = v2(14, 6)    -- space between the name and the selection box
local GAP = 4                -- space between boxes (the Flex `gap`, needs OpenMW 0.52)
local BACKING_PADDING = 4    -- space between the list and the edge of the backing
local ANIM_SECONDS = 0.15
local MIN_CONTRAST = 0.5     -- opacity of an unselected item
local BACKING_ALPHA = 0.4
local TEXT_COLOR                 = util.color.rgb(0.875, 0.788, 0.624)
local TEXT_OWNED_COLOR = util.color.rgb(1, 0.1, 0.1)
local TEXT_BLOCKED_COLOR = util.color.rgb(0.45, 0.45, 0.45) -- can't be activated
local BLOCKED_CONTRAST = 0.7  -- extra dimming for blocked items
local BACKING_COLOR = util.color.rgb(0, 0, 0)
local VERTICAL_ANCHOR   = v2(0.9, 0.5) -- where the selected item sits on screen
local VERTICAL_ANCHOR_OPPOSITE   = v2(0.1, 0.5) -- where the selected item sits on screen
local HORIZONTAL_ANCHOR        = v2(0.5, 0.9)
local HORIZONTAL_ANCHOR_OPPOSITE = v2(0.5, 0.1)

local white = ui.texture { path = "white" }

--- time. onFrame's dt may be zero while the world is paused, so use real time.

local fallbackClock = 0
local function now()
    if core.getRealTime then
        return core.getRealTime()
    end
    return fallbackClock
end

--- helpers

local function clamp(x, lo, hi)
    return math.max(lo, math.min(hi, x))
end

-- itemAt maps an unbounded virtual index onto 1..n.
local function itemAt(n, k)
    return ((k - 1) % n) + 1
end

-- wrapDelta is the shortest signed number of steps from a to b on a ring of n.
local function wrapDelta(a, b, n)
    local d = (b - a) % n
    if d > n / 2 then
        d = d - n
    end
    return d
end

local function nameOf(entity)
    if entity == nil or not entity:isValid() then
        return "?"
    end
    local record = entity.type.records[entity.recordId]
    local name = record and record.name
    if name == nil or name == "" then
        return tostring(entity.recordId)
    end
    return name
end

local sizeCache = {}
local function measure(name, textSize)
    local key = tostring(textSize) .. ":" .. name
    local size = sizeCache[key]
    if size == nil then
        --- guess size
        size = v2(#name * textSize * 0.55, textSize * 1.2) + PADDING * 2
        sizeCache[key] = size
    end
    return size
end

--- state

local state = nil

-- boxAt is the size of the selection box for item idx.
local function boxAt(s, idx)
    local box = s.boxes[idx]
    if box == nil then
        s.names[idx] = nameOf(s.items[idx])
        box = measure(s.names[idx], s.textSize)
        s.boxes[idx] = box
    end
    return box
end

local function setItems(s, items)
    s.items = items
    s.n = #items
    s.names = {}
    s.boxes = {}

    -- how many slots we show:
    -- one item: just it. two items: the other one is on both sides.
    -- otherwise, as many as asked for, but never more than we have.
    local n = s.n
    local shown
    if n <= 1 then
        shown = n
    elseif n == 2 then
        shown = math.min(s.count, 3)
    else
        shown = math.min(s.count, n)
    end
    s.shown = shown
    -- if even, prefer showing more of the Next items.
    s.before = math.floor((shown - 1) / 2)
    s.after = shown - 1 - s.before

    s.maxAlong = 0
    s.maxAcross = 0
    for idx = 1, n do
        local box = boxAt(s, idx)
        local along = s.vertical and box.y or box.x
        local across = s.vertical and box.x or box.y
        s.maxAlong = math.max(s.maxAlong, along)
        s.maxAcross = math.max(s.maxAcross, across)
    end

    -- The backing panel is the root widget, sized once to fit the list. It must
    -- not change as we cycle, so size it for the worst case: the largest
    -- stretch of names that can ever sit before the selected item, and the
    -- largest that can ever sit after it. The selected item's center stays a
    -- fixed distance from the start.
    local function alongOf(idx)
        local box = boxAt(s, idx)
        return s.vertical and box.y or box.x
    end
    local before, after = 0, 0
    for i = 1, n do
        local half = alongOf(i) / 2
        local toStart = half
        for d = 1, s.before do
            toStart = toStart + GAP + alongOf(itemAt(n, i - d))
        end
        local toEnd = half
        for d = 1, s.after do
            toEnd = toEnd + GAP + alongOf(itemAt(n, i + d))
        end
        before = math.max(before, toStart)
        after = math.max(after, toEnd)
    end
    local rootAlong = 2 * BACKING_PADDING + before + after
    local rootAcross = s.maxAcross + 2 * BACKING_PADDING
    local centerAlong = BACKING_PADDING + before
    if s.vertical then
        s.rootSize = v2(rootAcross, rootAlong)
        s.center = v2(rootAcross / 2, centerAlong)
        -- anchor so the selected item sits right on the on-screen position.
        s.anchor = v2(0.5, centerAlong / rootAlong)
    else
        s.rootSize = v2(rootAlong, rootAcross)
        s.center = v2(centerAlong, rootAcross / 2)
        s.anchor = v2(centerAlong / rootAlong, 0.5)
    end
end

local function render(s)
    local n = s.n
    if n == 0 or s.element == nil then
        return
    end
    local vertical = s.vertical
    local center = s.center

    local function along(k)
        local box = boxAt(s, itemAt(n, k))
        return vertical and box.y or box.x
    end
    local function axis(distance)
        return vertical and v2(0, distance) or v2(distance, 0)
    end

    local i = math.floor(s.pos)
    local f = s.pos - i

    -- offsets[k] is how far the center of virtual item k is from the center of
    -- virtual item i, along the list's axis.
    local lo = i - s.before - 1
    local hi = i + s.after + 1
    local offsets = { [i] = 0 }
    for k = i + 1, hi do
        offsets[k] = offsets[k - 1] + along(k - 1) / 2 + GAP + along(k) / 2
    end
    for k = i - 1, lo, -1 do
        offsets[k] = offsets[k + 1] - (along(k + 1) / 2 + GAP + along(k) / 2)
    end
    -- sliding by f of the way from item i to item i+1.
    local shift = f * offsets[i + 1]

    local children = {}

    -- backing panel, to keep the names readable. it fills the root widget.
    table.insert(children, {
        type = ui.TYPE.Image,
        props = {
            resource = white,
            color = BACKING_COLOR,
            alpha = BACKING_ALPHA * s.backgroundOpacity,
            relativeSize = v2(1, 1),
        },
    })

    -- names. One Flex widget lays out every visible item, and its `gap`
    -- property (OpenMW 0.52) puts GAP pixels between them. Items that have
    -- faded out stay in the list at zero opacity so everything keeps its
    -- place. Sliding is just moving the whole Flex.
    local items = {}
    local listAlong = GAP * (hi - lo)
    for k = lo, hi do
        local rel = k - s.pos
        -- closeness to the selection: 1 when selected, 0 when a full step away.
        local closeness = clamp(1 - math.abs(rel), 0, 1)
        -- items fade in and out as they cross the edges of the list.
        local outside = math.max(0, -s.before - rel, rel - s.after)
        local fade = clamp(1 - outside, 0, 1)
        local alpha = (MIN_CONTRAST + (1 - MIN_CONTRAST) * closeness) * fade
        local idx = itemAt(n, k)
        local box = boxAt(s, idx)
        listAlong = listAlong + (vertical and box.y or box.x)

        local props = {
            text = s.names[idx],
            textSize = s.textSize,
            textColor = TEXT_COLOR,
            alpha = alpha,
            autoSize = true,
            anchor = v2(0.5, 0.5),
            relativePosition = v2(0.5, 0.5),
            textShadow = true,
            textShadowColor = BACKING_COLOR,
        }

        if ownership.isOwned(s.items[idx]) then
            props.textColor = TEXT_OWNED_COLOR
        end
        if s.blocked ~= nil and s.items[idx] ~= nil and s.blocked[s.items[idx].id] then
            -- something is in front of it, so it can't be activated from here.
            props.textColor = TEXT_BLOCKED_COLOR
            props.alpha = props.alpha * BLOCKED_CONTRAST
        end

        -- Every item has its own border: a plain Widget with the standard MWUI
        -- borders template, sized to the item with relativeSize, so it always
        -- matches. It's only visible while the item is selected, and
        -- cross-fades as the selection slides past.
        local border = {
            type = ui.TYPE.Widget,
            template = interfaces.MWUI.templates.borders,
            props = {
                relativeSize = v2(1, 1),
                alpha = closeness * fade,
            },
        }

        table.insert(items, {
            type = ui.TYPE.Widget,
            props = { size = box },
            content = ui.content {
                border,
                {
                    type = ui.TYPE.Text,
                    props = props,
                },
            },
        })
    end

    -- The Flex starts at item lo. Put the center of item i on the center of
    -- the root, then slide by the fraction we are between i and i+1.
    local listStart = offsets[lo] - along(lo) / 2 - shift
    local listPosition
    local listSize
    if vertical then
        listPosition = v2(center.x - s.maxAcross / 2, center.y + listStart)
        listSize = v2(s.maxAcross, listAlong)
    else
        listPosition = v2(center.x + listStart, center.y - s.maxAcross / 2)
        listSize = v2(listAlong, s.maxAcross)
    end
    table.insert(children, {
        type = ui.TYPE.Flex,
        props = {
            horizontal = not vertical,
            autoSize = false,
            gap = GAP,
            -- `arrange` is the cross axis (centers names across the list's
            -- width when vertical); `align` would be the main axis.
            arrange = ui.ALIGNMENT.Center,
            position = listPosition,
            size = listSize,
        },
        content = ui.content(items),
    })

    s.element.layout.props.size = s.rootSize
    s.element.layout.props.anchor = s.anchor
    s.element.layout.content = ui.content(children)
    s.element:update()
end

--- public

local function close()
    ownership.clearCache()
    if state ~= nil then
        if state.element ~= nil then
            state.element:destroy()
        end
        state = nil
    end
end

---@param items table array of GameObjects, in display order
---@param index number 1-based index of the selected item
---@param options table { count = number of items to show (0 disables), vertical = bool }
local function open(items, index, options)
    close()
    options = options or {}
    local count = math.floor(options.count or 5)
    if count <= 0 or #items == 0 then
        return
    end

    local screenScale = math.max(1, ui.screenSize().y / 1080)
    local vertical = options.vertical ~= false
    local defaultLocation = options.defaultLocation ~= false
    local backgroundOpacity = options.backgroundOpacity
    if backgroundOpacity == nil then
        backgroundOpacity = 0
    end
    local s = {
        count = count,
        vertical = vertical,
        defaultLocation = defaultLocation,
        backgroundOpacity = backgroundOpacity,
        textSize = math.floor(BASE_TEXT_SIZE * screenScale + 0.5),
        pos = index,
        target = index,
        startPos = index,
        startTime = 0,
        animating = false,
    }
    setItems(s, items)

    local rPos = {
        [true] = {
            [true] = VERTICAL_ANCHOR,
            [false] = VERTICAL_ANCHOR_OPPOSITE,
        },
        [false] = {
            [true] = HORIZONTAL_ANCHOR,
            [false] = HORIZONTAL_ANCHOR_OPPOSITE,
        },
    }

    s.element = ui.create {
        layer = LAYER,
        type = ui.TYPE.Widget,
        props = {
            relativePosition = rPos[vertical][defaultLocation],
            anchor = s.anchor,
            size = s.rootSize,
        },
        content = ui.content {},
    }
    state = s
    render(s)
end

--- Call after the selection changed.
---@param items table array of GameObjects, in display order
---@param index number 1-based index of the newly selected item
---@param direction number|nil +1 if the player pressed next, -1 for previous.
local function select(items, index, direction)
    local s = state
    if s == nil then
        return
    end
    local oldN = s.n
    local oldIdx = (oldN > 0) and itemAt(oldN, s.target) or nil

    setItems(s, items)
    local n = s.n
    if n == 0 then
        close()
        return
    end

    if oldN == n and index == oldIdx then
        -- same selection. just redraw in case names changed.
        render(s)
        return
    end

    -- how many positions we moved, and which way (negative is previous).
    -- Landing a few places away happens when blocked items are skipped. Slide
    -- across them instead of jumping, as long as they're on screen.
    local step = nil
    if oldN == n and n > 1 then
        if direction == 1 or direction == -1 then
            local k = ((index - oldIdx) * direction) % n
            if k >= 1 and k <= math.max(s.shown, 1) then
                step = k * direction
            end
        else
            local d = wrapDelta(oldIdx, index, n)
            if d ~= 0 and math.abs(d) <= math.max(s.shown, 1) then
                step = d
            end
        end
    end

    if step ~= nil then
        -- animate, continuing from wherever we are right now.
        s.startPos = s.pos
        s.target = s.target + step
        s.startTime = now()
        s.animating = true
    else
        -- the list changed under us, or we jumped. snap.
        s.target = index
        s.pos = index
        s.animating = false
    end
    render(s)
end

--- Tell the carousel which items can't be activated (a set keyed by object id).
--- They're drawn grayed out. The set is kept by reference, so call this again
--- (or select) after changing it.
---@param blocked table|nil
local function setBlocked(blocked)
    local s = state
    if s == nil then
        return
    end
    s.blocked = blocked
    render(s)
end

local function onFrame(dt)
    fallbackClock = fallbackClock + (dt or 0)
    local s = state
    if s == nil or not s.animating then
        return
    end
    local t = (now() - s.startTime) / ANIM_SECONDS
    if t >= 1 then
        s.pos = s.target
        s.animating = false
    else
        local eased = 1 - (1 - t) ^ 3
        s.pos = s.startPos + (s.target - s.startPos) * eased
    end
    render(s)
end

return {
    open = open,
    select = select,
    setBlocked = setBlocked,
    close = close,
    onFrame = onFrame,
    isOpen = function() return state ~= nil end,
}
