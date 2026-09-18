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
local _ = require("gettext")

local Screen = Device.screen

local SubtitleSyncControls = InputContainer:extend{
    name = "subtitlesync_controls",
    reader_ui = nil,
    is_playing = false,
    height = nil,
}

function SubtitleSyncControls:init()
    self.height = self.height or Screen:scaleBySize(58)
    self:buildButtons()
    self:updateDimensions()
    self:reserveReaderSpace()
end

function SubtitleSyncControls:buildButtons()
    local button_width = math.floor(Screen:getWidth() / 5)
    local button_height = self.height - 2 * Size.padding.small

    self.back_button = Button:new{
        text = _("Back"),
        width = button_width,
        height = button_height,
        callback = function()
            self.reader_ui:handleEvent(Event:new("GotoViewRel", -1))
        end,
    }

    self.play_pause_button = Button:new{
        text = _("Play"),
        width = button_width,
        height = button_height,
        callback = function()
            self:onTogglePlayPause()
        end,
    }

    self.forward_button = Button:new{
        text = _("Forward"),
        width = button_width,
        height = button_height,
        callback = function()
            self.reader_ui:handleEvent(Event:new("GotoViewRel", 1))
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
    self[1] = self.button_group
end

function SubtitleSyncControls:updateDimensions()
    local footer_height = 0
    local width = Screen:getWidth()
    local height = Screen:getHeight()
    if self.reader_ui and self.reader_ui.view then
        width = self.reader_ui.view.dimen.w
        height = self.reader_ui.view.dimen.h
        if self.reader_ui.view.footer_visible then
            footer_height = self.reader_ui.view.footer:getHeight()
        end
    end
    self.dimen = Geom:new{
        x = 0,
        y = height - footer_height - self.height,
        w = width,
        h = self.height,
    }
end

function SubtitleSyncControls:reserveReaderSpace()
    if not (self.reader_ui and self.reader_ui.view) then return end
    local view = self.reader_ui.view
    if view._subtitlesync_original_recalculate then return end

    local controls = self
    view._subtitlesync_original_recalculate = view.recalculate
    view.recalculate = function(reader_view, ...)
        local ret = reader_view._subtitlesync_original_recalculate(reader_view, ...)
        if controls.reader_ui == reader_view.ui and reader_view.visible_area then
            reader_view.visible_area.h = math.max(0, reader_view.visible_area.h - controls.height)
            reader_view.ui:handleEvent(Event:new("ViewRecalculate", reader_view.visible_area, reader_view.page_area))
        end
        return ret
    end
    view:recalculate()
end

function SubtitleSyncControls:releaseReaderSpace()
    if not (self.reader_ui and self.reader_ui.view) then return end
    local view = self.reader_ui.view
    if view._subtitlesync_original_recalculate then
        view.recalculate = view._subtitlesync_original_recalculate
        view._subtitlesync_original_recalculate = nil
        view:recalculate()
    end
end

function SubtitleSyncControls:onTogglePlayPause()
    self.is_playing = not self.is_playing
    self.play_pause_button:setText(self.is_playing and _("Pause") or _("Play"), self.play_pause_button.width)
    UIManager:setDirty(self.reader_ui.dialog, "partial")
end

function SubtitleSyncControls:onScreenResize()
    self:buildButtons()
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

    local group_size = self.button_group:getSize()
    local group_x = x + math.floor((self.dimen.w - group_size.w) / 2)
    local group_y = y + math.floor((self.dimen.h - group_size.h) / 2)
    self.button_group:paintTo(bb, group_x, group_y)
end

return SubtitleSyncControls
