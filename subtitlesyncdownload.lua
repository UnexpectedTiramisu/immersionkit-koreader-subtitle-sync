local ffiUtil = require("ffi/util")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local md5 = require("ffi/sha2").md5
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")

local SubtitleSyncDownload = {}
SubtitleSyncDownload.__index = SubtitleSyncDownload

SubtitleSyncDownload.BLOCK_TIMEOUT = 3
SubtitleSyncDownload.TOTAL_TIMEOUT = 10

local function defaultRequest(request)
    return socket.skip(1, http.request(request))
end

local function isHtmlDocument(path)
    local size = lfs.attributes(path, "size")
    if not size or size == 0 then return false end

    local handle = io.open(path, "rb")
    if not handle then return false end
    local prefix = handle:read(4096) or ""
    handle:close()
    prefix = prefix:lower()
    return prefix:find("<!doctype%s+html") ~= nil
        or prefix:find("<html[%s>]") ~= nil
end

function SubtitleSyncDownload:new(options)
    options = options or {}
    return setmetatable({
        temp_dir = assert(options.temp_dir),
        request = options.request or defaultRequest,
        set_timeout = options.set_timeout or function(block, total)
            socketutil:set_timeout(block, total)
        end,
        reset_timeout = options.reset_timeout or function()
            socketutil:reset_timeout()
        end,
        block_timeout = options.block_timeout or self.BLOCK_TIMEOUT,
        total_timeout = options.total_timeout or self.TOTAL_TIMEOUT,
    }, self)
end

function SubtitleSyncDownload:getPath(document_id)
    return ffiUtil.joinPath(self.temp_dir, "subtitle-" .. md5(document_id) .. ".html")
end

function SubtitleSyncDownload:download(document_id, remote_url)
    local parsed = socket_url.parse(remote_url)
    if not parsed or parsed.scheme ~= "http" or not parsed.host then
        return nil, "Subtitle URL must use HTTP"
    end

    local final_path = self:getPath(document_id)
    local partial_path = final_path .. ".part"
    os.remove(partial_path)
    local handle, open_err = io.open(partial_path, "wb")
    if not handle then return nil, open_err or "could not create subtitle file" end

    self.set_timeout(self.block_timeout, self.total_timeout)
    local requested, code, _headers, status = pcall(self.request, {
        url = remote_url,
        method = "GET",
        headers = {
            ["Accept-Encoding"] = "identity",
        },
        sink = socketutil.file_sink(handle),
    })
    self.reset_timeout()
    pcall(handle.close, handle)

    if not requested then
        os.remove(partial_path)
        return nil, tostring(code)
    end
    if tonumber(code) ~= 200 then
        os.remove(partial_path)
        return nil, status or tostring(code or "network unreachable")
    end
    if not isHtmlDocument(partial_path) then
        os.remove(partial_path)
        return nil, "server response was not a nonempty HTML document"
    end

    local renamed, rename_err = os.rename(partial_path, final_path)
    if not renamed then
        os.remove(partial_path)
        return nil, rename_err or "could not finalize subtitle file"
    end
    return final_path
end

return SubtitleSyncDownload
