local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local SubtitleSyncDictionary = {}

local function pack(...)
    return { n = select("#", ...), ... }
end

local function defaultNotify(event_name, window, window_count)
    UIManager:broadcastEvent(Event:new(event_name, window, window_count))
end

function SubtitleSyncDictionary:getWindowCount(dictionary_class)
    dictionary_class = dictionary_class or require("ui/widget/dictquicklookup")
    local count = 0
    for _, window in ipairs(dictionary_class.window_list) do
        if not window.is_wiki then count = count + 1 end
    end
    return count
end

function SubtitleSyncDictionary:install(dictionary_class, notify)
    dictionary_class = dictionary_class or require("ui/widget/dictquicklookup")
    if dictionary_class.subtitlesync_dictionary_hooks_installed then
        return false
    end
    notify = notify or defaultNotify

    local original_init = dictionary_class.init
    local original_close_widget = dictionary_class.onCloseWidget

    dictionary_class.init = function(window, ...)
        local results = pack(original_init(window, ...))
        if not window.is_wiki then
            notify("DictionaryWindowOpened", window,
                self:getWindowCount(dictionary_class))
        end
        return unpack(results, 1, results.n)
    end

    dictionary_class.onCloseWidget = function(window, ...)
        local was_tracked = false
        if not window.is_wiki then
            for _, tracked_window in ipairs(dictionary_class.window_list) do
                if tracked_window == window then
                    was_tracked = true
                    break
                end
            end
        end

        local results = pack(original_close_widget(window, ...))
        if was_tracked then
            notify("DictionaryWindowClosed", window,
                self:getWindowCount(dictionary_class))
        end
        return unpack(results, 1, results.n)
    end

    dictionary_class.subtitlesync_dictionary_hooks_installed = true
    return true
end

return SubtitleSyncDictionary
