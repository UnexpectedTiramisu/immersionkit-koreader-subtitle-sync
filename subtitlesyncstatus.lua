local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local Session = require("subtitlesyncsession")
local UIManager = require("ui/uimanager")

local SubtitleSyncStatus = {}

function SubtitleSyncStatus:_showState(text)
    Notification:notify(text, Notification.SOURCE_ALWAYS_SHOW)
end

function SubtitleSyncStatus:_showError(text)
    UIManager:show(InfoMessage:new{
        text = text,
    })
end

function SubtitleSyncStatus:state(owner, generation, key, text)
    if not Session:acceptReport(owner, generation, "state", key) then
        return false
    end
    self:_showState(text)
    return true
end

function SubtitleSyncStatus:error(owner, generation, key, text)
    if not Session:acceptReport(owner, generation, "error", key) then
        return false
    end
    self:_showError(text)
    return true
end

return SubtitleSyncStatus
