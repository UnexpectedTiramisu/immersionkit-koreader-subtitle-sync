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
    return true
end

function SubtitleSyncSession:claim(owner, file)
    local active = self._active
    if not active or active.owner ~= nil then return nil end
    if normalizedPath(file) ~= active.pending_file then return nil end

    active.owner = owner
    active.current_file = active.pending_file
    active.pending_file = nil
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
