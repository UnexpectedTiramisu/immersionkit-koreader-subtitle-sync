local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local SubtitleSyncSession = {
    _active = nil,
    _next_generation = 0,
}

local function normalizedPath(path)
    if not path then return nil end
    return ffiUtil.realpath(path) or path:gsub("/+$", "")
end

local function cleanTempDir(temp_dir)
    local path = temp_dir and temp_dir:gsub("/+$", "")
    if not path or path:match("([^/]+)$") ~= ".subtitletmp" then
        return nil, "refusing to clean an unexpected Subtitle Sync directory"
    end

    local attributes, attr_err = lfs.symlinkattributes(path)
    if not attributes then
        if attr_err then
            logger.dbg("SubtitleSyncSession: temporary directory is absent:", attr_err)
        end
        return true
    end
    if attributes.mode ~= "directory" then
        return nil, "refusing to clean a non-directory Subtitle Sync path"
    end
    return ffiUtil.purgeDir(path)
end

function SubtitleSyncSession:_finishActive()
    local active = self._active
    if not active then return true end

    self._active = nil
    if active.connection then
        local stopped, stop_err = pcall(active.connection.stop, active.connection)
        if not stopped then
            logger.warn("SubtitleSyncSession: failed to stop connection:", stop_err)
        end
    end
    local ok, err = cleanTempDir(active.temp_dir)
    if not ok then
        logger.warn("SubtitleSyncSession: failed to clean temporary directory:", err)
    end
    return ok, err
end

function SubtitleSyncSession:start(owner, temp_dir)
    local ok, err = self:_finishActive()
    if not ok then return nil, err end

    ok, err = cleanTempDir(temp_dir)
    if not ok then return nil, err end
    ok, err = util.makePath(temp_dir)
    if not ok then return nil, err end

    self._next_generation = self._next_generation + 1
    self._active = {
        generation = self._next_generation,
        owner = owner,
        temp_dir = normalizedPath(temp_dir),
        current_file = nil,
        pending_file = nil,
        connection = nil,
        documents = {},
        document_revision = 0,
        target_document_id = nil,
        displayed_document_id = nil,
        pending_document_id = nil,
        downloading_document_id = nil,
        pending_syncs = {},
        playback_states = {},
        navigation_subtitle_indexes = {},
        cue_caches = {},
        dictionary_window_count = 0,
        dictionary_paused_by_client = false,
        last_state_key = nil,
        last_error_key = nil,
    }
    return self._active.generation
end

function SubtitleSyncSession:prepareHandoff(owner, generation, file)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return nil, "Subtitle Sync session ownership changed"
    end
    active.pending_file = normalizedPath(file)
    active.pending_document_id = nil
    return true
end

function SubtitleSyncSession:prepareDocumentHandoff(owner, generation, document_id, file)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return nil, "Subtitle Sync session ownership changed"
    end
    if active.target_document_id ~= document_id or active.documents[document_id] ~= normalizedPath(file) then
        return nil, "Subtitle Sync document was superseded"
    end
    active.pending_file = normalizedPath(file)
    active.pending_document_id = document_id
    return true
end

function SubtitleSyncSession:claim(owner, file)
    local active = self._active
    if not active or active.owner ~= nil then return nil end
    if normalizedPath(file) ~= active.pending_file then return nil end

    active.owner = owner
    active.current_file = active.pending_file
    active.displayed_document_id = active.pending_document_id
    active.pending_file = nil
    active.pending_document_id = nil
    for document_id in pairs(active.pending_syncs) do
        if document_id ~= active.displayed_document_id
            and document_id ~= active.target_document_id then
            active.pending_syncs[document_id] = nil
        end
    end
    return active.generation
end

function SubtitleSyncSession:isOwner(owner, generation)
    local active = self._active
    return active ~= nil
        and active.owner == owner
        and active.generation == generation
end

function SubtitleSyncSession:setConnection(owner, generation, connection)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return nil, "Subtitle Sync session ownership changed"
    end
    if active.connection and active.connection ~= connection then
        return nil, "Subtitle Sync session already has a connection"
    end
    active.connection = connection
    return true
end

function SubtitleSyncSession:getConnection(owner, generation)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.connection
end

function SubtitleSyncSession:isConnection(generation, connection)
    local active = self._active
    return active ~= nil
        and active.generation == generation
        and active.connection == connection
end

function SubtitleSyncSession:getConnectionOwner(generation, connection)
    if not self:isConnection(generation, connection) then return nil end
    return self._active.owner
end

function SubtitleSyncSession:updateDictionaryWindowCount(
        owner, generation, window_count, allow_play)
    if not self:isOwner(owner, generation) then
        return nil, "Subtitle Sync session ownership changed"
    end
    if type(window_count) ~= "number"
            or window_count < 0
            or window_count ~= math.floor(window_count) then
        return nil, "dictionary window count must be a non-negative integer"
    end

    local active = self._active
    active.dictionary_window_count = window_count
    if window_count > 0 then
        if active.dictionary_paused_by_client then return false end
        active.dictionary_paused_by_client = true
        return "pause"
    end
    if active.dictionary_paused_by_client then
        active.dictionary_paused_by_client = false
        if allow_play then
            return "play"
        end
    end
    return false
end

function SubtitleSyncSession:rollbackDictionaryPlaybackCommand(
        owner, generation, command)
    if not self:isOwner(owner, generation) then return false end
    local active = self._active
    if command == "pause" then
        active.dictionary_paused_by_client = false
    elseif command == "play" then
        active.dictionary_paused_by_client = true
    else
        return false
    end
    return true
end

function SubtitleSyncSession:beginDocument(owner, generation, document_id)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return nil, "Subtitle Sync session ownership changed"
    end

    if active.target_document_id ~= document_id then
        for pending_document_id in pairs(active.pending_syncs) do
            if pending_document_id ~= active.displayed_document_id then
                active.pending_syncs[pending_document_id] = nil
            end
        end
        active.target_document_id = document_id
        active.downloading_document_id = nil
        active.pending_syncs[document_id] = nil
        active.playback_states[document_id] = nil
        active.navigation_subtitle_indexes[document_id] = nil
        active.document_revision = active.document_revision + 1
    end

    local cached_path = active.documents[document_id]
    if cached_path then
        return "cached", cached_path
    end
    if active.downloading_document_id == document_id then
        return "pending"
    end

    active.document_revision = active.document_revision + 1
    active.downloading_document_id = document_id
    return "download", active.document_revision
end

function SubtitleSyncSession:beginWaiting(owner, generation)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return nil, "Subtitle Sync session ownership changed"
    end

    active.target_document_id = nil
    active.downloading_document_id = nil
    active.pending_syncs = {}
    active.playback_states = {}
    active.navigation_subtitle_indexes = {}
    active.document_revision = active.document_revision + 1
    return true
end

function SubtitleSyncSession:isDocumentCurrent(owner, generation, document_id, revision)
    local active = self._active
    return active ~= nil
        and active.owner == owner
        and active.generation == generation
        and active.target_document_id == document_id
        and active.downloading_document_id == document_id
        and active.document_revision == revision
end

function SubtitleSyncSession:finishDocument(owner, generation, document_id, revision, file)
    if not self:isDocumentCurrent(owner, generation, document_id, revision) then
        return nil, "Subtitle Sync document was superseded"
    end
    local active = self._active
    active.downloading_document_id = nil
    active.documents[document_id] = normalizedPath(file)
    return true
end

function SubtitleSyncSession:failDocument(owner, generation, document_id, revision)
    if not self:isDocumentCurrent(owner, generation, document_id, revision) then return false end
    self._active.downloading_document_id = nil
    return true
end

function SubtitleSyncSession:isDocumentDisplayed(owner, generation, document_id)
    return self:isOwner(owner, generation)
        and self._active.displayed_document_id == document_id
end

function SubtitleSyncSession:getDisplayedDocumentId(owner, generation)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.displayed_document_id
end

function SubtitleSyncSession:getTargetDocumentId(owner, generation)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.target_document_id
end

function SubtitleSyncSession:recordSync(generation, event)
    local active = self._active
    if not active or active.generation ~= generation then return false end
    if event.documentId ~= active.target_document_id
        and event.documentId ~= active.displayed_document_id then
        return false
    end
    local previous_state = active.playback_states[event.documentId]
    active.playback_states[event.documentId] = {
        documentId = event.documentId,
        subtitleIndex = event.subtitleIndex,
        currentTimeMs = event.currentTimeMs,
        paused = event.paused,
    }
    if event.subtitleIndex >= 0 then
        active.navigation_subtitle_indexes[event.documentId] = event.subtitleIndex
    end
    if event.subtitleIndex == -1 then
        active.pending_syncs[event.documentId] = nil
    elseif not previous_state
            or previous_state.subtitleIndex ~= event.subtitleIndex
            or active.pending_syncs[event.documentId] then
        active.pending_syncs[event.documentId] = event
    end
    return true
end

function SubtitleSyncSession:getPlaybackState(owner, generation, document_id)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.playback_states[document_id]
end

function SubtitleSyncSession:getNavigationSubtitleIndex(owner, generation, document_id)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.navigation_subtitle_indexes[document_id]
end

function SubtitleSyncSession:getPendingSync(owner, generation, document_id)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.pending_syncs[document_id]
end

function SubtitleSyncSession:takePendingSync(owner, generation, document_id)
    local event = self:getPendingSync(owner, generation, document_id)
    if event then self._active.pending_syncs[document_id] = nil end
    return event
end

function SubtitleSyncSession:setCueCache(owner, generation, document_id, cache)
    if not self:isOwner(owner, generation) then
        return nil, "Subtitle Sync session ownership changed"
    end
    if self._active.documents[document_id] == nil then
        return nil, "Subtitle Sync document is not cached"
    end
    self._active.cue_caches[document_id] = cache
    return true
end

function SubtitleSyncSession:getCueCache(owner, generation, document_id)
    if not self:isOwner(owner, generation) then return nil end
    return self._active.cue_caches[document_id]
end

function SubtitleSyncSession:guard(generation, callback)
    return function(...)
        local active = self._active
        if active and active.generation == generation then
            return callback(...)
        end
    end
end

function SubtitleSyncSession:acceptReport(owner, generation, report_type, key)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return false
    end

    local field
    if report_type == "state" then
        field = "last_state_key"
    elseif report_type == "error" then
        field = "last_error_key"
    else
        return false
    end

    if active[field] == key then return false end
    active[field] = key
    if report_type == "state" and key == "connected" then
        active.last_error_key = nil
    end
    return true
end

function SubtitleSyncSession:release(owner, generation)
    local active = self._active
    if not active or active.owner ~= owner or active.generation ~= generation then
        return false, "stale"
    end

    active.owner = nil
    if active.pending_file then
        return true, "handoff"
    end

    local ok, err = self:_finishActive()
    return ok, "ended", err
end

function SubtitleSyncSession:getActiveGeneration()
    return self._active and self._active.generation
end

return SubtitleSyncSession
