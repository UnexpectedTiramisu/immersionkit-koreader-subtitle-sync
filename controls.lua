local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local Screen = Device.screen

local SubtitleSyncControls = InputContainer:extend{
    name = "subtitlesync_controls",
    reader_ui = nil,
    paused = nil,
    subtitles_visible = true,
    current_cue = nil,
    current_cue_boxes = nil,
    can_back = false,
    can_forward = false,
    playback_ready = false,
    on_back = nil,
    on_play_pause = nil,
    on_forward = nil,
    on_toggle_subtitles = nil,
    button_height = nil,
    vertical_padding = nil,
    height = nil,
    space_reserved = false,
}

function SubtitleSyncControls:init()
    self.button_height = self.button_height or Screen:scaleBySize(54)
    self.vertical_padding = self.vertical_padding or Size.padding.large
    self.height = self.height or 2 * self.button_height
        + Size.padding.small + 2 * self.vertical_padding
    self:buildButtons()
    self:updateDimensions()
    self:reserveReaderSpace()
end

function SubtitleSyncControls:buildButtons()
    if self.control_group then
        self.control_group:free()
    elseif self.button_group then
        self.button_group:free()
    end
    local button_width = math.floor(Screen:getWidth() / 5)
    local button_height = math.min(
        self.button_height, self.height - 2 * Size.padding.small)

    self.back_button = Button:new{
        text = _("Back"),
        width = button_width,
        height = button_height,
        callback = function()
            if self.on_back then self.on_back() end
        end,
    }

    self.play_pause_button = Button:new{
        text = _("Play"),
        width = button_width,
        height = button_height,
        callback = function()
            if self.on_play_pause then self.on_play_pause() end
        end,
    }

    self.forward_button = Button:new{
        text = _("Forward"),
        width = button_width,
        height = button_height,
        callback = function()
            if self.on_forward then self.on_forward() end
        end,
    }

    self.subtitle_visibility_button = Button:new{
        text = self.subtitles_visible and _("Hide subtitles") or _("Show subtitles"),
        width = button_width,
        height = button_height,
        callback = function()
            local visible = not self.subtitles_visible
            if self.on_toggle_subtitles then
                self.on_toggle_subtitles(visible)
            end
        end,
    }

    self.button_group = HorizontalGroup:new{
        HorizontalSpan:new{ width = Size.padding.large },
        self.back_button,
        HorizontalSpan:new{ width = Size.padding.large },
        self.play_pause_button,
        HorizontalSpan:new{ width = Size.padding.large },
        self.forward_button,
        HorizontalSpan:new{ width = Size.padding.large },
    }
    self.control_group = VerticalGroup:new{
        self.subtitle_visibility_button,
        VerticalSpan:new{ width = Size.padding.small },
        self.button_group,
    }
    self[1] = self.control_group
    self:applyPlaybackState(false)
end

function SubtitleSyncControls:getFooterHeight()
    local view = self.reader_ui and self.reader_ui.view
    if view and view.footer_visible and view.footer then
        return view.footer:getHeight()
    end
    return 0
end

function SubtitleSyncControls:updateDimensions()
    local width = Screen:getWidth()
    local height = Screen:getHeight()
    self.dimen = Geom:new{
        x = 0,
        y = height - self:getFooterHeight() - self.height,
        w = width,
        h = self.height,
    }
    self:registerTouchZones({
        {
            id = "subtitlesync_control_strip_tap",
            ges = "tap",
            screen_zone = {
                ratio_x = 0,
                ratio_y = self.dimen.y / height,
                ratio_w = 1,
                ratio_h = self.dimen.h / height,
            },
            handler = function()
                -- Buttons receive the gesture first as child widgets. Consume
                -- taps in the remaining strip so they cannot reach the book.
                return true
            end,
        },
    })
end

function SubtitleSyncControls:getPageMargins(include_controls)
    local ui = self.reader_ui
    local typeset = ui and ui.typeset
    local margins = typeset and typeset.unscaled_margins
    if not margins then return nil end

    local footer_height = 0
    if ui.view and ui.view.footer_visible and ui.view.footer
            and not ui.view.footer.settings.reclaim_height then
        footer_height = ui.view.footer:getHeight()
    end
    if include_controls then
        -- The strip is always above a visible footer, including when the user
        -- normally allows that footer to overlap the document.
        footer_height = self:getFooterHeight()
    end

    return Screen:scaleBySize(margins[1]),
        Screen:scaleBySize(margins[2]),
        Screen:scaleBySize(margins[3]),
        Screen:scaleBySize(margins[4]) + footer_height
            + (include_controls and self.height or 0)
end

function SubtitleSyncControls:setReservedPageMargins(include_controls, update_position)
    local ui = self.reader_ui
    if not (ui and ui.document and ui.document.setPageMargins) then return false end
    local left, top, right, bottom = self:getPageMargins(include_controls)
    if not left then return false end

    ui.document:setPageMargins(left, top, right, bottom)
    self.space_reserved = include_controls
    if update_position then
        ui:handleEvent(Event:new("UpdatePos"))
    end
    return true
end

function SubtitleSyncControls:reserveReaderSpace(update_position)
    return self:setReservedPageMargins(true, update_position ~= false)
end

function SubtitleSyncControls:releaseReaderSpace()
    if not self.space_reserved then return end
    -- ReaderUI is normally already closing here. Restore CREngine's regular
    -- margin without scheduling a redundant rerender of the outgoing document.
    self:setReservedPageMargins(false, false)
end

function SubtitleSyncControls:applyPlaybackState(mark_dirty)
    self.play_pause_button:setText(
        self.paused == false and _("Pause") or _("Play"),
        self.play_pause_button.width)
    self.back_button:enableDisable(self.playback_ready and self.can_back)
    self.play_pause_button:enableDisable(
        self.playback_ready and type(self.paused) == "boolean")
    self.forward_button:enableDisable(self.playback_ready and self.can_forward)
    self.subtitle_visibility_button:setText(
        self.subtitles_visible and _("Hide subtitles") or _("Show subtitles"),
        self.subtitle_visibility_button.width)
    self.subtitle_visibility_button:enableDisable(self.playback_ready)
    if mark_dirty ~= false then
        UIManager:setDirty(self.reader_ui.dialog, "partial", self.dimen)
    end
end

function SubtitleSyncControls:setSubtitleVisibility(visible)
    if type(visible) ~= "boolean" or self.subtitles_visible == visible then
        return false
    end
    self.subtitles_visible = visible
    self:applyPlaybackState()
    return true
end

function SubtitleSyncControls:getCurrentCueBoxes()
    local document = self.reader_ui and self.reader_ui.document
    local cue = self.current_cue
    if not (document and cue and cue.xpointer and cue.end_xpointer
            and document.getScreenBoxesFromPositions) then
        return {}
    end
    local ok, boxes = pcall(document.getScreenBoxesFromPositions, document,
        cue.xpointer, cue.end_xpointer, true)
    if not ok or type(boxes) ~= "table" then return {} end
    return boxes
end

function SubtitleSyncControls:getUnderlineDirtyBox(box)
    local document = self.reader_ui and self.reader_ui.document
    local is_vertical = document
        and document.isVerticalText
        and document:isVerticalText()
    local thickness = math.max(1, math.ceil(Size.line.thick))
    if is_vertical then
        return Geom:new{
            x = math.floor(box.x + box.w - Size.line.thick),
            y = math.floor(box.y),
            w = thickness,
            h = math.ceil(box.h),
        }
    end
    return Geom:new{
        x = math.floor(box.x),
        y = math.floor(box.y + box.h - 1),
        w = math.ceil(box.w),
        h = thickness,
    }
end

function SubtitleSyncControls:dirtyCueBoxes(boxes)
    if not (self.reader_ui and self.reader_ui.dialog) then return end
    for _, box in ipairs(boxes or {}) do
        if box.x and box.y and box.w and box.h then
            UIManager:setDirty(self.reader_ui.dialog, "partial",
                self:getUnderlineDirtyBox(box))
        end
    end
end

function SubtitleSyncControls:setCurrentCueUnderline(cue)
    local same_cue = self.current_cue == cue
        or (self.current_cue and cue
            and self.current_cue.xpointer == cue.xpointer
            and self.current_cue.end_xpointer == cue.end_xpointer)
    local old_boxes = self.current_cue_boxes or self:getCurrentCueBoxes()
    self.current_cue = cue
    local new_boxes = self:getCurrentCueBoxes()
    self.current_cue_boxes = new_boxes
    if same_cue then
        return false
    end
    self:dirtyCueBoxes(old_boxes)
    self:dirtyCueBoxes(new_boxes)
    return true
end

function SubtitleSyncControls:setPlaybackState(state)
    state = state or {}
    local paused = state.paused
    local playback_ready = state.ready == true
    local can_back = state.can_back == true
    local can_forward = state.can_forward == true
    if self.paused == paused
            and self.playback_ready == playback_ready
            and self.can_back == can_back
            and self.can_forward == can_forward then
        return false
    end
    self.paused = paused
    self.playback_ready = playback_ready
    self.can_back = can_back
    self.can_forward = can_forward
    self:applyPlaybackState()
    return true
end

function SubtitleSyncControls:onSetDimensions()
    self:buildButtons()
    self:updateDimensions()
    self:reserveReaderSpace()
    UIManager:setDirty(self.reader_ui.dialog, "partial")
end

function SubtitleSyncControls:onSetPageMargins()
    -- ReaderTypeset handles the user's new margins before plugin modules see
    -- this event. Add the strip reservation back to those updated values.
    self:reserveReaderSpace()
end

function SubtitleSyncControls:onReaderFooterVisibilityChange()
    self:updateDimensions()
    self:reserveReaderSpace()
    UIManager:setDirty(self.reader_ui.dialog, "partial")
end

function SubtitleSyncControls:paintTo(bb, x, y)
    self:updateDimensions()
    x = self.dimen.x
    y = self.dimen.y
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x, y, self.dimen.w, self.dimen.h, Size.border.thin, Blitbuffer.COLOR_BLACK)

    local group_size = self.control_group:getSize()
    local group_x = x + math.floor((self.dimen.w - group_size.w) / 2)
    local group_y = y + math.floor((self.dimen.h - group_size.h) / 2)
    self.control_group:paintTo(bb, group_x, group_y)

    for _, box in ipairs(self.current_cue_boxes or {}) do
        if self.view and self.view.drawHighlightRect then
            self.view:drawHighlightRect(bb, x, y, box, "underscore")
        else
            bb:paintRect(box.x, box.y + box.h - 1, box.w, Size.line.thick,
                Blitbuffer.COLOR_BLACK)
        end
    end
end

return SubtitleSyncControls
