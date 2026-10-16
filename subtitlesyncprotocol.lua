local JSON = require("json")

-- since this plugin works with native sockets, some caution is needed.
-- max buffer and line size are enforced
-- validators for incoming messages
-- encoding for outgoing messages
-- messages can be queued

local SubtitleSyncProtocol = {}
SubtitleSyncProtocol.__index = SubtitleSyncProtocol

SubtitleSyncProtocol.DEFAULT_MAX_LINE_SIZE = 64 * 1024
SubtitleSyncProtocol.DEFAULT_MAX_BUFFER_SIZE = 256 * 1024
SubtitleSyncProtocol.DEFAULT_MAX_OUTGOING_MESSAGES = 64

local function protocolError(code, message, event_type)
    return {
        code = code,
        message = message,
        event_type = event_type,
    }
end

local function isNonEmptyString(value)
    return type(value) == "string" and value ~= ""
end

local function isNonNegativeInteger(value)
    return type(value) == "number"
        and value >= 0
        and value == math.floor(value)
end

local function isSubtitleIndex(value)
    return type(value) == "number"
        and value >= -1
        and value == math.floor(value)
end

local validators = {
    wait_on_load = function()
        return true
    end,
    subtitle_available = function(event)
        if not isNonEmptyString(event.documentId) then
            return nil, "documentId must be a non-empty string"
        end
        if not isNonEmptyString(event.url) then
            return nil, "url must be a non-empty string"
        end
        return true
    end,
    state = function(event)
        if not isNonEmptyString(event.documentId) then
            return nil, "documentId must be a non-empty string"
        end
        if not isNonEmptyString(event.url) then
            return nil, "url must be a non-empty string"
        end
        if not isSubtitleIndex(event.subtitleIndex) then
            return nil, "subtitleIndex must be an integer of -1 or greater"
        end
        if not isNonNegativeInteger(event.currentTimeMs) then
            return nil, "currentTimeMs must be a non-negative integer"
        end
        if type(event.paused) ~= "boolean" then
            return nil, "paused must be a boolean"
        end
        return true
    end,
    sync = function(event)
        if not isNonEmptyString(event.documentId) then
            return nil, "documentId must be a non-empty string"
        end
        if not isSubtitleIndex(event.subtitleIndex) then
            return nil, "subtitleIndex must be an integer of -1 or greater"
        end
        if not isNonNegativeInteger(event.currentTimeMs) then
            return nil, "currentTimeMs must be a non-negative integer"
        end
        if type(event.paused) ~= "boolean" then
            return nil, "paused must be a boolean"
        end
        return true
    end,
    error = function(event)
        if not isNonEmptyString(event.message) then
            return nil, "message must be a non-empty string"
        end
        return true
    end,
}

function SubtitleSyncProtocol:new(options)
    options = options or {}
    return setmetatable({
        receive_buffer = "",
        outgoing = {},
        max_line_size = options.max_line_size or self.DEFAULT_MAX_LINE_SIZE,
        max_buffer_size = options.max_buffer_size or self.DEFAULT_MAX_BUFFER_SIZE,
        max_outgoing_messages = options.max_outgoing_messages or self.DEFAULT_MAX_OUTGOING_MESSAGES,
    }, self)
end

function SubtitleSyncProtocol:validateEvent(event)
    if type(event) ~= "table" then
        return nil, protocolError("invalid_event", "event must be a JSON object")
    end
    if not isNonEmptyString(event.type) then
        return nil, protocolError("invalid_event", "type must be a non-empty string")
    end

    local validator = validators[event.type]
    if not validator then
        return nil, protocolError("unsupported_event", "unsupported event type", event.type)
    end
    local ok, message = validator(event)
    if not ok then
        return nil, protocolError("invalid_event", message, event.type)
    end
    return event
end

function SubtitleSyncProtocol:decodeLine(line)
    local ok, event = pcall(JSON.decode, line, JSON.decode.simple)
    if not ok then
        return nil, protocolError("invalid_json", tostring(event))
    end
    return self:validateEvent(event)
end

function SubtitleSyncProtocol:feed(chunk)
    local events = {}
    local errors = {}

    if type(chunk) ~= "string" then
        table.insert(errors, protocolError("invalid_chunk", "socket data must be a string"))
        return events, errors, false
    end
    if #self.receive_buffer + #chunk > self.max_buffer_size then
        self.receive_buffer = ""
        table.insert(errors, protocolError("buffer_limit", "receive buffer limit exceeded"))
        return events, errors, true
    end

    self.receive_buffer = self.receive_buffer .. chunk
    while true do
        local newline = self.receive_buffer:find("\n", 1, true)
        if not newline then break end

        local line = self.receive_buffer:sub(1, newline - 1)
        self.receive_buffer = self.receive_buffer:sub(newline + 1)
        if line:sub(-1) == "\r" then
            line = line:sub(1, -2)
        end
        if #line > self.max_line_size then
            self.receive_buffer = ""
            table.insert(errors, protocolError("line_limit", "message line limit exceeded"))
            return events, errors, true
        end
        if line ~= "" then
            local event, err = self:decodeLine(line)
            if event then
                table.insert(events, event)
            else
                table.insert(errors, err)
            end
        end
    end

    if #self.receive_buffer > self.max_line_size then
        self.receive_buffer = ""
        table.insert(errors, protocolError("line_limit", "unterminated message line limit exceeded"))
        return events, errors, true
    end
    return events, errors, false
end

local function encodeJson(value)
    local ok, encoded = pcall(JSON.encode, value)
    if not ok then
        return nil, protocolError("encode_failed", tostring(encoded))
    end
    return encoded .. "\n"
end

function SubtitleSyncProtocol:encodeCommand(command, argument)
    if command == "get_state" or command == "play" or command == "pause" then
        if argument ~= nil then
            return nil, protocolError("invalid_command", command .. " does not accept an argument")
        end
        return encodeJson({ type = command })
    end
    if command == "seek" then
        if not isNonNegativeInteger(argument) then
            return nil, protocolError("invalid_command", "seek requires a non-negative subtitle index")
        end
        return encodeJson({
            type = "seek",
            subtitleIndex = argument,
        })
    end
    if command == "subtitle-visibility" then
        if type(argument) ~= "boolean" then
            return nil, protocolError("invalid_command", "subtitle-visibility requires a boolean argument")
        end
        return encodeJson({
            type = "set_subtitle_visibility",
            visible = argument,
        })
    end
    return nil, protocolError("unsupported_command", "unsupported command", command)
end

function SubtitleSyncProtocol:discardStaleOutgoing(generation)
    local kept = {}
    local discarded = 0
    for _, item in ipairs(self.outgoing) do
        if item.generation == generation then
            table.insert(kept, item)
        else
            discarded = discarded + 1
        end
    end
    self.outgoing = kept
    return discarded
end

function SubtitleSyncProtocol:queueCommand(generation, command, argument)
    if not isNonNegativeInteger(generation) then
        return nil, protocolError("invalid_generation", "generation must be a non-negative integer")
    end

    local encoded, err = self:encodeCommand(command, argument)
    if not encoded then return nil, err end

    self:discardStaleOutgoing(generation)
    if #self.outgoing >= self.max_outgoing_messages then
        return nil, protocolError("queue_full", "outgoing command queue is full")
    end
    table.insert(self.outgoing, {
        generation = generation,
        data = encoded,
    })
    return true
end

function SubtitleSyncProtocol:peekOutgoing(generation)
    self:discardStaleOutgoing(generation)
    local item = self.outgoing[1]
    return item and item.data or nil
end

function SubtitleSyncProtocol:popOutgoing(generation)
    self:discardStaleOutgoing(generation)
    local item = table.remove(self.outgoing, 1)
    return item and item.data or nil
end

function SubtitleSyncProtocol:getOutgoingCount()
    return #self.outgoing
end

function SubtitleSyncProtocol:resetTransport()
    self.receive_buffer = ""
    self.outgoing = {}
end

return SubtitleSyncProtocol
