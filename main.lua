local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local DictionaryHooks = require("subtitlesyncdictionary")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local Session = require("subtitlesyncsession")
local Status = require("subtitlesyncstatus")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template

local SubtitleSync = WidgetContainer:extend{
    name = "subtitlesync",
    is_doc_only = false,
    settings_key = "subtitlesync",
    default_settings = {
        host = "fedora-streamer",
        port = 12035,
        temp_dir_name = ".subtitletmp",
        auto_resume_after_dictionary = false,
    },
}

function SubtitleSync:init()
    self.is_closing = false
    DictionaryHooks:install()
    DictionaryHooks:installHighlight(self.ui.highlight)
    self.settings = G_reader_settings:readSetting(self.settings_key, self.default_settings)
    if self.ui.document and self:isSubtitleSyncDocument(self.ui.document.file) then
        self:excludeDocumentFromStatistics(self.ui.document)
        self:installSubtitleStyle()
    end
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)

    if self.ui.document then
        self.session_generation = Session:claim(self, self.ui.document.file)
    end
end

function SubtitleSync:readSubtitleStyle()
    local css_path = ffiUtil.joinPath(self.path, "subtitles.css")
    local handle, open_err = io.open(css_path, "rb")
    if not handle then return nil, open_err end
    local css = handle:read("*a")
    handle:close()
    if css == "" then return nil, "Subtitle Sync stylesheet is empty" end
    return css
end

function SubtitleSync:installSubtitleStyle()
    local styletweak = self.ui and self.ui.styletweak
    if not styletweak or self.subtitle_style_getter then return false end

    local css, css_err = self:readSubtitleStyle()
    if not css then
        logger.warn("SubtitleSync: could not read subtitle stylesheet:", css_err)
        return false
    end
    local original_get_css = styletweak.getCssText
    self.subtitle_style_original_getter = original_get_css
    self.subtitle_style_getter = function(style_tweak)
        local existing_css = original_get_css(style_tweak)
        local plugin_css = css
        if existing_css and existing_css ~= "" then
            return existing_css .. "\n" .. plugin_css
        end
        return plugin_css
    end
    styletweak.getCssText = self.subtitle_style_getter
    return true
end

function SubtitleSync:restoreSubtitleStyle()
    local styletweak = self.ui and self.ui.styletweak
    if styletweak and styletweak.getCssText == self.subtitle_style_getter then
        styletweak.getCssText = self.subtitle_style_original_getter
    end
    self.subtitle_style_getter = nil
    self.subtitle_style_original_getter = nil
end

function SubtitleSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("subtitle_sync_enter", {
        category = "none",
        event = "EnterSubtitleSync",
        title = _("Enter Subtitle Sync"),
        filemanager = true,
        general = true,
    })
end

function SubtitleSync:addToMainMenu(menu_items)
    menu_items.subtitlesync = {
        text = _("Enter Subtitle Sync"),
        sorting_hint = "main",
        callback = function()
            self:launch()
        end,
    }

    if self.ui.document then
        if self.session_generation then
            menu_items.subtitle_sync_handoff_test = {
                text = _("Simulate subtitle document handoff"),
                sorting_hint = "more_tools",
                callback = function()
                    self:onSimulateSubtitleDocument()
                end,
            }
        end
        return
    end

    menu_items.subtitle_sync_settings = {
        text = _("Subtitle Sync"),
        sorting_hint = "network",
        sub_item_table = {
            {
                text = _("Resume after dictionary closes"),
                checked_func = function()
                    return self.settings.auto_resume_after_dictionary == true
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    self.settings.auto_resume_after_dictionary =
                        self.settings.auto_resume_after_dictionary ~= true
                    G_reader_settings:saveSetting(self.settings_key, self.settings)
                    if touchmenu_instance then
                        touchmenu_instance:updateItems()
                    end
                end,
            },
            {
                text_func = function()
                    return T(_("Server: %1:%2"), self.settings.host, self.settings.port)
                end,
                enabled_func = function()
                    return false
                end,
            },
            {
                text = _("Configure server"),
                callback = function(touchmenu_instance)
                    local dialog
                    dialog = MultiInputDialog:new{
                        title = _("Subtitle Sync server"),
                        fields = {
                            {
                                text = self.settings.host or self.default_settings.host,
                                description = _("Server address"),
                                hint = "hostname or IP address",
                            },
                            {
                                text = tostring(self.settings.port or self.default_settings.port),
                                description = _("Server port"),
                                input_type = "number",
                                hint = "12035",
                            },
                        },
                        buttons = {
                            {
                                {
                                    text = _("Cancel"),
                                    id = "close",
                                    callback = function()
                                        UIManager:close(dialog)
                                    end,
                                },
                                {
                                    text = _("Save"),
                                    callback = function()
                                        local fields = dialog:getFields()
                                        local host = util.trim(fields[1] or "")
                                        local port = tonumber(fields[2])
                                        if host == "" then
                                            UIManager:show(InfoMessage:new{ text = _("Enter a server address.") })
                                            return
                                        end
                                        if not port or port % 1 ~= 0 or port < 1 or port > 65535 then
                                            UIManager:show(InfoMessage:new{ text = _("Enter a port from 1 to 65535.") })
                                            return
                                        end
                                        self.settings.host = host
                                        self.settings.port = port
                                        G_reader_settings:saveSetting(self.settings_key, self.settings)
                                        UIManager:close(dialog)
                                        if touchmenu_instance then
                                            touchmenu_instance:updateItems()
                                        end
                                        UIManager:show(InfoMessage:new{ text = _("Subtitle Sync server saved.") })
                                    end,
                                },
                            },
                        },
                    }
                    UIManager:show(dialog)
                    dialog:onShowKeyboard()
                end,
            },
        },
    }
end

function SubtitleSync:getBundledDocumentPath(source_name, target_name)
    local temp_dir = self:getTempDir()
    local ok, err = util.makePath(temp_dir)
    if not ok then
        return nil, err
    end

    local source = ffiUtil.joinPath(self.path, source_name)
    local target = ffiUtil.joinPath(temp_dir, target_name)
    local copy_err = ffiUtil.copyFile(source, target)
    if copy_err then
        return nil, copy_err
    end
    return target
end

function SubtitleSync:getTempDir()
    local home_dir = G_reader_settings:readSetting("home_dir") or Device.home_dir or DataStorage:getDataDir()
    return ffiUtil.joinPath(home_dir, self.settings.temp_dir_name or self.default_settings.temp_dir_name)
end

function SubtitleSync:isSubtitleSyncDocument(file)
    if not file then return false end

    local current_file = G_reader_settings:readSetting("subtitlesync_current_file")
    local real_file = ffiUtil.realpath(file) or file
    if current_file and real_file == (ffiUtil.realpath(current_file) or current_file) then
        return true
    end

    local temp_dir = ffiUtil.realpath(self:getTempDir()) or self:getTempDir()
    temp_dir = temp_dir:gsub("/+$", "")
    return real_file == temp_dir
        or util.stringStartsWith(real_file, temp_dir .. "/")
end

function SubtitleSync:onDocSettingsLoad(_, document)
    if document and self:isSubtitleSyncDocument(document.file) then
        self:excludeDocumentFromStatistics(document)
    end
end

function SubtitleSync:excludeDocumentFromStatistics(document)
    document.exclude_from_reading_statistics = true
    if self.statistics_document == document then return end

    local statistics = self.ui and self.ui.statistics
    if statistics and statistics.document == document and not document.is_pic then
        self.statistics_document = document
        self.statistics_document_was_pic = document.is_pic
        document.is_pic = true
        self.ui:registerPostReaderReadyCallback(function()
            self:restoreStatisticsDocumentType()
        end)
    end
end

function SubtitleSync:restoreStatisticsDocumentType()
    if not self.statistics_document then return end
    self.statistics_document.is_pic = self.statistics_document_was_pic
    self.statistics_document = nil
    self.statistics_document_was_pic = nil
end

function SubtitleSync:getSampleDocumentPath()
    return self:getBundledDocumentPath("sample.html", "subtitle-sync-sample.html")
end

function SubtitleSync:getHandoffDocumentPath()
    return self:getBundledDocumentPath("handoff.html", "subtitle-sync-handoff.html")
end

function SubtitleSync:attachReaderControls()
    if self.controls or not (self.ui and self.ui.document and self.ui.view) then return end
    if not self.session_generation then return end
    if not self:isSubtitleSyncDocument(self.ui.document.file) then return end

    local SubtitleSyncControls = require("controls")
    self.controls = SubtitleSyncControls:new{
        reader_ui = self.ui,
        on_back = function()
            self:onSubtitleControlSeek(-1)
        end,
        on_play_pause = function()
            self:onSubtitleControlPlayPause()
        end,
        on_forward = function()
            self:onSubtitleControlSeek(1)
        end,
        on_toggle_subtitles = function(visible)
            if self:sendSubtitleCommand("subtitle-visibility", visible) then
                self.controls:setSubtitleVisibility(visible)
            end
        end,
    }
    self[1] = self.controls
    self.ui.subtitle_sync_controls = self.controls
    self.ui.view:registerViewModule("subtitlesync_controls", self.controls)
    UIManager:setDirty(self.ui.dialog, "partial")
end

function SubtitleSync:applySubtitleDocumentLanguage()
    local document = self.ui and self.ui.document
    if not document or not self:isSubtitleSyncDocument(document.file) then return end

    local handle = io.open(document.file, "rb")
    if not handle then return end
    local html = handle:read(4096) or ""
    handle:close()

    local html_attributes = html:match("<html([^>]*)>")
    if not html_attributes then return end
    local language = html_attributes:match([[%slang%s*=%s*"([^"]+)"]])
    language = language and util.trim(language)
    if not language or language == "" then return end

    -- ReaderUI has already stored the document metadata by ReaderReady. CRe
    -- may omit HTML lang when a title is present, so fill it from the source.
    if self.ui.doc_props then
        self.ui.doc_props.language = language
    end
    if self.ui.doc_settings then
        local props = self.ui.doc_settings:readSetting("doc_props") or {}
        props.language = language
        self.ui.doc_settings:saveSetting("doc_props", props)
    end
end

function SubtitleSync:onReaderReady()
    self:applySubtitleDocumentLanguage()
    self:attachReaderControls()
    if not self.session_generation then return end

    local filename = ffiUtil.basename(self.ui.document.file)
    local document_id = Session:getDisplayedDocumentId(self, self.session_generation)
    if filename == "subtitle-sync-sample.html" then
        Status:state(self, self.session_generation, "waiting", _("Waiting for subtitles…"))
    elseif filename == "subtitle-sync-handoff.html"
        or document_id then
        Status:state(self, self.session_generation, "document_opened", _("Subtitle document opened."))
    end
    if document_id then
        self:prepareSubtitleNavigation(document_id)
    end
    self:updateSubtitleControls()
    self:ensureConnection()
    self:reconcileDictionaryWindows()
end

function SubtitleSync:getConnection()
    if not self.session_generation then return nil end
    return Session:getConnection(self, self.session_generation)
end

function SubtitleSync:ensureConnection()
    local connection = self:getConnection()
    if connection then
        connection:ownerChanged()
        return connection
    end

    local SubtitleSyncConnection = require("subtitlesyncconnection")
    connection = SubtitleSyncConnection:new{
        host = self.settings.host,
        port = self.settings.port,
        generation = self.session_generation,
    }
    local ok, err = Session:setConnection(self, self.session_generation, connection)
    if not ok then
        Status:error(self, self.session_generation, "connection_owner", err)
        return nil
    end
    connection:start()
    return connection
end

function SubtitleSync:isActiveSubtitleReader()
    return not self.is_closing
        and self.ui
        and self.ui.document
        and self.session_generation
        and Session:isOwner(self, self.session_generation)
        and self:isSubtitleSyncDocument(self.ui.document.file)
end

function SubtitleSync:sendDictionaryPlaybackCommand(command)
    if not command or command == false then return command ~= nil end
    local connection = self:getConnection()
    if not connection then return false end
    local queued, queue_err = connection:queueCommand(command, nil, command == "pause")
    if not queued then
        Status:error(self, self.session_generation,
            "dictionary_" .. command,
            T(_("Could not send dictionary %1 command: %2"), command, queue_err))
        return false
    end
    return true
end

function SubtitleSync:sendSubtitleCommand(command, argument)
    local connection = self:getConnection()
    if not connection then return false end
    local queued, queue_err = connection:queueCommand(command, argument)
    if not queued then
        Status:error(self, self.session_generation,
            "control_" .. command,
            T(_("Could not send %1 command: %2"), command, queue_err))
        return false
    end
    return true
end

function SubtitleSync:updateSubtitleControls()
    if not self.controls or not self.session_generation then return end
    local displayed_id = Session:getDisplayedDocumentId(self, self.session_generation)
    local target_id = Session:getTargetDocumentId(self, self.session_generation)
    local state = displayed_id
        and Session:getPlaybackState(self, self.session_generation, displayed_id)
    local cache = displayed_id
        and Session:getCueCache(self, self.session_generation, displayed_id)
    local navigation_index = displayed_id
        and Session:getNavigationSubtitleIndex(
            self, self.session_generation, displayed_id)
    local ready = displayed_id ~= nil
        and displayed_id == target_id
        and state ~= nil
        and cache ~= nil
        and cache.locations_valid == true
    local navigation = ready and self:getSubtitleNavigation() or nil
    self.controls:setPlaybackState{
        ready = ready,
        paused = state and state.paused,
        can_back = navigation
            and navigation:getAdjacentCue(cache, navigation_index, -1) ~= nil,
        can_forward = navigation
            and navigation:getAdjacentCue(cache, navigation_index, 1) ~= nil,
    }
end

function SubtitleSync:onSubtitleControlPlayPause()
    local document_id = Session:getDisplayedDocumentId(self, self.session_generation)
    if document_id ~= Session:getTargetDocumentId(self, self.session_generation) then return end
    local state = Session:getPlaybackState(self, self.session_generation, document_id)
    if not state or type(state.paused) ~= "boolean" then return end
    self:sendSubtitleCommand(state.paused and "play" or "pause")
end

function SubtitleSync:onSubtitleControlSeek(direction)
    local document_id = Session:getDisplayedDocumentId(self, self.session_generation)
    if document_id ~= Session:getTargetDocumentId(self, self.session_generation) then return end
    local state = Session:getPlaybackState(self, self.session_generation, document_id)
    local navigation_index = Session:getNavigationSubtitleIndex(
        self, self.session_generation, document_id)
    local cache = Session:getCueCache(self, self.session_generation, document_id)
    if not state or navigation_index == nil
            or not cache or not cache.locations_valid then return end
    local cue = self:getSubtitleNavigation():getAdjacentCue(
        cache, navigation_index, direction)
    if cue then self:sendSubtitleCommand("seek", cue.index) end
end

function SubtitleSync:updateDictionaryWindows(window_count, allow_play)
    if not self:isActiveSubtitleReader() then return false end
    if self.dictionary_selection_pending then window_count = math.max(1, window_count) end
    local command, update_err = Session:updateDictionaryWindowCount(
        self, self.session_generation, window_count, allow_play)
    if command == nil then
        logger.warn("SubtitleSync: could not update dictionary state:", update_err)
        return false
    end
    local sent = self:sendDictionaryPlaybackCommand(command)
    if not sent and command and command ~= false then
        Session:rollbackDictionaryPlaybackCommand(
            self, self.session_generation, command)
    end
    return sent
end

function SubtitleSync:reconcileDictionaryWindows()
    if not self:isActiveSubtitleReader() then return false end
    return self:updateDictionaryWindows(
        DictionaryHooks:getWindowCount(),
        self.settings.auto_resume_after_dictionary == true)
end

function SubtitleSync:onSubtitleSyncWordSelected(highlight)
    if not self:isActiveSubtitleReader() or highlight ~= self.ui.highlight then return end
    self.dictionary_selection_pending = true
    self:updateDictionaryWindows(DictionaryHooks:getWindowCount(), false)
end

function SubtitleSync:onSubtitleSyncSelectionCleared(highlight)
    if highlight ~= self.ui.highlight or not self.dictionary_selection_pending then return end
    self.dictionary_selection_pending = false
    self:onDictionaryWindowClosed(nil, DictionaryHooks:getWindowCount())
end

function SubtitleSync:onDictionaryWindowOpened(_, window_count)
    self.dictionary_selection_pending = false
    self:updateDictionaryWindows(window_count, false)
end

function SubtitleSync:onDictionaryWindowClosed(_, window_count)
    local allow_play = self.settings.auto_resume_after_dictionary == true
        and not self.is_closing
        and self.ui
        and not self.ui.tearing_down
    self:updateDictionaryWindows(window_count, allow_play)
end

function SubtitleSync:onSubtitleSyncServerEvent(event)
    if not Session:isOwner(self, self.session_generation) then return end

    if event.type == "wait_on_load" then
        self:onSubtitleWaitOnLoad()
    elseif event.type == "subtitle_available" or event.type == "state" then
        self:onSubtitleDocumentAvailable(event)
    elseif event.type == "sync" then
        if Session:recordSync(self.session_generation, event) then
            self:updateSubtitleControls()
            self:applyPendingSubtitleSync(event.documentId)
        end
    elseif event.type == "error" then
        Status:error(self, self.session_generation, "server_" .. event.message, event.message)
    else
        logger.info("SubtitleSync: received server event", event.type, event.documentId)
    end
end

function SubtitleSync:onSubtitleWaitOnLoad()
    local reset, reset_err = Session:beginWaiting(self, self.session_generation)
    if not reset then
        Status:error(self, self.session_generation, "waiting_session", reset_err)
        return
    end
    self:updateSubtitleControls()
    Status:state(self, self.session_generation, "waiting", _("Waiting for subtitles…"))
    if ffiUtil.basename(self.ui.document.file) == "subtitle-sync-sample.html" then return end

    local sample_document, sample_err = self:getSampleDocumentPath()
    if not sample_document then
        Status:error(self, self.session_generation, "welcome_document", sample_err)
        return
    end
    local prepared, handoff_err = Session:prepareHandoff(
        self, self.session_generation, sample_document)
    if not prepared then
        Status:error(self, self.session_generation, "welcome_handoff", handoff_err)
        return
    end
    G_reader_settings:saveSetting("subtitlesync_current_file", sample_document)
    self.ui:switchDocument(sample_document, true)
end

function SubtitleSync:getSubtitleNavigation()
    if self.subtitle_navigation then return self.subtitle_navigation end
    local SubtitleSyncNavigation = require("subtitlesyncnavigation")
    self.subtitle_navigation = SubtitleSyncNavigation:new{
        document = self.ui.document,
        file = self.ui.document.file,
        reader_ui = self.ui,
    }
    return self.subtitle_navigation
end

function SubtitleSync:prepareSubtitleNavigation(document_id)
    local navigation = self:getSubtitleNavigation()
    local cache = Session:getCueCache(self, self.session_generation, document_id)
    if not cache then
        local discovered, discover_err = navigation:discover()
        if not discovered then
            Status:error(self, self.session_generation, "anchor_discovery",
                T(_("Could not read subtitle anchors: %1"), discover_err))
            return
        end
        local stored, store_err = Session:setCueCache(
            self, self.session_generation, document_id, discovered)
        if not stored then
            logger.dbg("SubtitleSync: discarded stale anchor discovery:", store_err)
            return
        end
        cache = discovered
    end

    local resolved, resolve_err = navigation:resolveLocations(cache)
    if not resolved then
        Status:error(self, self.session_generation, "anchor_locations",
            T(_("Could not locate subtitle anchors: %1"), resolve_err))
        return
    end
    self:updateSubtitleControls()
    local playback_state = Session:getPlaybackState(
        self, self.session_generation, document_id)
    if playback_state then
        local subtitle_index = playback_state.subtitleIndex
        if subtitle_index < 0 then
            subtitle_index = Session:getNavigationSubtitleIndex(
                self, self.session_generation, document_id) or -1
        end
        self:updateCurrentCueUnderline(document_id, subtitle_index)
    end
    self:applyPendingSubtitleSync(document_id)
end

function SubtitleSync:applyPendingSubtitleSync(document_id)
    if not Session:isDocumentDisplayed(self, self.session_generation, document_id) then return end
    local cache = Session:getCueCache(self, self.session_generation, document_id)
    if not cache or not cache.locations_valid then return end

    local event = Session:takePendingSync(self, self.session_generation, document_id)
    if not event then return end
    local navigated, navigation_err = self:getSubtitleNavigation():navigate(
        cache, event.subtitleIndex)
    self:updateCurrentCueUnderline(document_id, event.subtitleIndex)
    if not navigated then
        Status:error(self, self.session_generation, "subtitle_index_" .. event.subtitleIndex,
            T(_("Could not locate subtitle %1: %2"), event.subtitleIndex, navigation_err))
    end
end

function SubtitleSync:updateCurrentCueUnderline(document_id, subtitle_index)
    local cache = Session:getCueCache(self, self.session_generation, document_id)
    local cue = cache and cache.by_index[subtitle_index]
    if self.controls then
        self.controls:setCurrentCueUnderline(cue)
    end
    return true
end

function SubtitleSync:onSetDimensions()
    if not self.session_generation then return end
    local document_id = Session:getDisplayedDocumentId(self, self.session_generation)
    if not document_id then return end
    local cache = Session:getCueCache(self, self.session_generation, document_id)
    if cache then
        self:getSubtitleNavigation():invalidateLocations(cache)
        -- The control strip reapplies its CREngine margin during the same
        -- SetDimensions event. Resolve against that final layout even when its
        -- rerender completed before this plugin handler was reached.
        self:prepareSubtitleNavigation(document_id)
    end
end

function SubtitleSync:onDocumentRerendered()
    if not self.session_generation then return end
    local document_id = Session:getDisplayedDocumentId(self, self.session_generation)
    if document_id then self:prepareSubtitleNavigation(document_id) end
end

function SubtitleSync:openSubtitleDocument(document_id, file)
    if Session:isDocumentDisplayed(self, self.session_generation, document_id) then return true end

    local ok, err = Session:prepareDocumentHandoff(
        self, self.session_generation, document_id, file)
    if not ok then return nil, err end

    G_reader_settings:saveSetting("subtitlesync_current_file", file)
    self.ui:switchDocument(file, true)
    return true
end

function SubtitleSync:onSubtitleDocumentAvailable(event)
    local action, value = Session:beginDocument(
        self, self.session_generation, event.documentId)
    if not action then
        Status:error(self, self.session_generation, "document_session", value)
        return
    end

    if event.type == "state" then
        Session:recordSync(self.session_generation, event)
    end
    self:updateSubtitleControls()
    if action == "pending" then return end
    if action == "cached" then
        local opened, open_err = self:openSubtitleDocument(event.documentId, value)
        if not opened then
            Status:error(self, self.session_generation, "document_handoff", open_err)
        else
            self:applyPendingSubtitleSync(event.documentId)
        end
        return
    end

    local revision = value
    Status:state(self, self.session_generation, "downloading", _("Downloading subtitles…"))
    local SubtitleSyncDownload = require("subtitlesyncdownload")
    local downloader = SubtitleSyncDownload:new{
        temp_dir = self:getTempDir(),
    }
    local file, download_err = downloader:download(event.documentId, event.url)
    if not file then
        Session:failDocument(self, self.session_generation, event.documentId, revision)
        Status:error(self, self.session_generation,
            "download_" .. event.documentId,
            T(_("Could not download subtitles: %1"), download_err))
        return
    end

    local accepted, stale_err = Session:finishDocument(
        self, self.session_generation, event.documentId, revision, file)
    if not accepted then
        os.remove(file)
        logger.dbg("SubtitleSync: discarded stale subtitle download:", stale_err)
        return
    end

    local opened, open_err = self:openSubtitleDocument(event.documentId, file)
    if not opened then
        Status:error(self, self.session_generation, "document_handoff", open_err)
    end
end

function SubtitleSync:onNetworkDisconnected()
    local connection = self:getConnection()
    if connection then connection:onNetworkDisconnected() end
end

function SubtitleSync:onNetworkConnected()
    local connection = self:getConnection()
    if connection then connection:onNetworkConnected() end
end

function SubtitleSync:onSuspend()
    local connection = self:getConnection()
    if connection then connection:onSuspend() end
end

function SubtitleSync:onResume()
    local connection = self:getConnection()
    if connection then connection:onResume() end
end

function SubtitleSync:onCloseWidget()
    self.is_closing = true
    self:restoreStatisticsDocumentType()
    self:restoreSubtitleStyle()
    if self.controls then
        self.controls:releaseReaderSpace()
        if self.ui and self.ui.view and self.ui.view.view_modules then
            self.ui.view.view_modules.subtitlesync_controls = nil
        end
        if self.ui then
            self.ui.subtitle_sync_controls = nil
        end
        self.controls = nil
        self[1] = nil
    end

    if self.session_generation then
        local _, state = Session:release(self, self.session_generation)
        if state == "ended" then
            G_reader_settings:delSetting("subtitlesync_current_file")
        end
        self.session_generation = nil
    end
end

-- SimpleUI recognizes launch without using KOReader lifecycle handlers such as onShow.
-- It may call the file-manager instance even while a reader is open.
function SubtitleSync:launch()
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    local plugin = reader and reader.subtitlesync or self
    return plugin:onEnterSubtitleSync()
end

function SubtitleSync:onEnterSubtitleSync()
    local generation, session_err = Session:start(self, self:getTempDir())
    if not generation then
        UIManager:show(InfoMessage:new{
            text = session_err or _("Could not start Subtitle Sync."),
        })
        return
    end
    self.session_generation = generation

    local sample_document, err = self:getSampleDocumentPath()
    if not sample_document then
        local message = err or _("Could not prepare the welcome document.")
        Status:error(self, self.session_generation, "welcome_document", message)
        Session:release(self, self.session_generation)
        self.session_generation = nil
        return
    end

    local ok, handoff_err = Session:prepareHandoff(self, self.session_generation, sample_document)
    if not ok then
        local message = handoff_err or _("Could not open Subtitle Sync.")
        Status:error(self, self.session_generation, "welcome_handoff", message)
        Session:release(self, self.session_generation)
        self.session_generation = nil
        return
    end

    G_reader_settings:saveSetting("subtitlesync_current_file", sample_document)

    if self.ui.document then
        self.ui:switchDocument(sample_document, true)
        return
    end

    local function before_open_callback()
        self.ui.tearing_down = true
        self.ui.dithered = nil
        if self.ui.menu then
            self.ui.menu:onCloseFileManagerMenu()
        end
    end
    self.ui:openFile(sample_document, nil, before_open_callback)
end

function SubtitleSync:onSimulateSubtitleDocument()
    if not Session:isOwner(self, self.session_generation) then return end

    local handoff_document, err = self:getHandoffDocumentPath()
    if not handoff_document then
        local message = err or _("Could not prepare the handoff test document.")
        Status:error(self, self.session_generation, "handoff_document", message)
        return
    end

    local ok, handoff_err = Session:prepareHandoff(self, self.session_generation, handoff_document)
    if not ok then
        local message = handoff_err or _("Could not transfer the Subtitle Sync session.")
        Status:error(self, self.session_generation, "handoff_session", message)
        return
    end

    G_reader_settings:saveSetting("subtitlesync_current_file", handoff_document)
    self.ui:switchDocument(handoff_document, true)
end

return SubtitleSync
