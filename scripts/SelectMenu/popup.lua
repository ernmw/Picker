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
local pself = require("openmw.self")
local core = require("openmw.core")
local ui = require("openmw.ui")
local util = require("openmw.util")
local types = require("openmw.types")
local interfaces = require("openmw.interfaces")

-- The popup for the currently selected object.
-- If the (OpenMW) UI Toolkit is installed, we use its tooltips, which look
-- identical to the ones you'd see when hovering over an object normally.
-- If not, we fall back to a simple name box.

local fallbackText = nil
local fallback = nil

local function ensureFallback()
    if fallback ~= nil then
        return
    end
    fallbackText = ui.create {
        template = interfaces.MWUI.templates.textParagraph,
        props = {
            textAlignV = ui.ALIGNMENT.Center,
            textAlignH = ui.ALIGNMENT.Center,
            text = "placeholder",
            size = util.vector2(400, 0),
        },
    }
    fallback = ui.create {
        layer = "Notification",
        template = interfaces.MWUI.templates.boxTransparent,
        props = {
            visible = false,
            relativePosition = util.vector2(0.5, 1),
            anchor = util.vector2(0.5, 1),
            position = util.vector2(0, -48),
        },
        content = ui.content {
            {
                type = ui.TYPE.Flex,
                props = { horizontal = false, autoSize = true },
                content = ui.content {
                    { props = { size = util.vector2(10, 10) } },
                    fallbackText,
                    { props = { size = util.vector2(10, 10) } },
                },
            },
        },
    }
end

local function describe(entity)
    local record = entity.type.records[entity.recordId]
    local text = (record and record.name) or entity.recordId
    if entity.type == types.Door then
        local destCell = types.Door.destCell(entity)
        if destCell ~= nil and destCell.name ~= nil and destCell.name ~= "" then
            text = text .. "\n" .. destCell.name
        end
    end
    return text
end

local function show(entity)
    if interfaces.UTKTooltips then
        interfaces.UTKTooltips.setTooltip {
            object = entity,
            observer = pself,
        }
        return
    end
    ensureFallback()
    fallbackText.layout.props.text = describe(entity)
    fallbackText:update()
    fallback.layout.props.visible = true
    fallback:update()
end

local function hide()
    if interfaces.UTKTooltips then
        interfaces.UTKTooltips.setTooltip(nil)
    end
    if fallback ~= nil and fallback.layout.props.visible then
        fallback.layout.props.visible = false
        fallback:update()
    end
end

return {
    show = show,
    hide = hide,
}
