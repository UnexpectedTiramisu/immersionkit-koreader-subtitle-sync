local NetworkMgr = require("ui/network/manager")
local Protocol = require("subtitlesyncprotocol")
local Session = require("subtitlesyncsession")
local Status = require("subtitlesyncstatus")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local socket = require("socket")
local _ = require("gettext")
local T = ffiUtil.template

local SubtitleSyncConnection = {}
SubtitleSyncConnection.__index = SubtitleSyncConnection

SubtitleSyncConnection.POLL_INTERVAL = 0.1
SubtitleSyncConnection.CONNECT_TIMEOUT = 5
SubtitleSyncConnection.MAX_IO_PER_POLL = 8
SubtitleSyncConnection.MAX_RECONNECT_DELAY = 10

local function connectInProgress(err)
    if not err then return false end
    local message = err:lower()
    return message == "timeout"
        or message:find("in progress", 1, true) ~= nil
        or message:find("would block", 1, true) ~= nil
end

local function alreadyConnected(err)
    return err and err:lower():find("already connected", 1, true) ~= nil
end

function SubtitleSyncConnection:new(options)
    options = options or {}
    local connection = setmetatable({
        host = assert(options.host),
        port = assert(options.port),
        generation = assert(options.generation),
        protocol = options.protocol or Protocol:new(),
        socket_module = options.socket_module or socket,
        network_manager = options.network_manager or NetworkMgr,
        ui_manager = options.ui_manager or UIManager,
        session = options.session or Session,
        status = options.status or Status,
        now = options.now or os.time,
        poll_interval = options.poll_interval or self.POLL_INTERVAL,
        connect_timeout = options.connect_timeout or self.CONNECT_TIMEOUT,
        max_io_per_poll = options.max_io_per_poll or self.MAX_IO_PER_POLL,
        state = "stopped",
        reconnect_delay = 1,
        running = false,
        suspended = false,
        send_offset = 1,
        last_error_message = nil,
    }, self)
    connection.poll_task = function()
        connection.poll_scheduled = false
        connection:_poll()
    end
    connection.reconnect_task = function()
        connection.reconnect_scheduled = false
        connection:_beginConnect(true)
    end
    connection.network_ready_task = function()
        if connection:_isActive() and not connection.suspended then
            connection:_beginConnect(false)
        end
    end
    return connection
end

function SubtitleSyncConnection:_isActive()
    return self.running and self.session:isConnection(self.generation, self)
end

function SubtitleSyncConnection:_owner()
    return self.session:getConnectionOwner(self.generation, self)
end

function SubtitleSyncConnection:_reportState(key, text)
    local owner = self:_owner()
    if owner then
        self.status:state(owner, self.generation, key, text)
    end
end

function SubtitleSyncConnection:_reportError(key, text)
    local owner = self:_owner()
    if owner then
        self.status:error(owner, self.generation, key, text)
    end
end

function SubtitleSyncConnection:_closeSocket()
    if self.socket then
        pcall(self.socket.close, self.socket)
        self.socket = nil
    end
    self.send_offset = 1
    self.protocol:resetTransport()
end

function SubtitleSyncConnection:_cancelPoll()
    if self.poll_scheduled then
        self.ui_manager:unschedule(self.poll_task)
        self.poll_scheduled = false
    end
end

function SubtitleSyncConnection:_cancelReconnect()
    if self.reconnect_scheduled then
        self.ui_manager:unschedule(self.reconnect_task)
        self.reconnect_scheduled = false
    end
end

function SubtitleSyncConnection:_schedulePoll()
    if not self:_isActive() or self.suspended or self.poll_scheduled then return end
    self.poll_scheduled = true
    self.ui_manager:scheduleIn(self.poll_interval, self.poll_task)
end

function SubtitleSyncConnection:_scheduleReconnect(err)
    if not self:_isActive() or self.suspended then return end
    self:_closeSocket()
    self:_cancelPoll()

    self.last_error_message = err or _("Connection failed.")
    local error_text = T(_("Could not connect to Subtitle Sync at %1:%2: %3"),
        self.host, self.port, self.last_error_message)
    self:_reportError("connection", error_text)

    if not self.network_manager:isConnected() then
        self.state = "waiting_network"
        return
    end
    if self.reconnect_scheduled then return end

    self.state = "reconnecting"
    self:_reportState("reconnecting", _("Subtitle Sync disconnected. Reconnecting…"))
    local delay = self.reconnect_delay
    self.reconnect_delay = math.min(delay * 2, self.MAX_RECONNECT_DELAY)
    self.reconnect_scheduled = true
    self.ui_manager:scheduleIn(delay, self.reconnect_task)
end

function SubtitleSyncConnection:_markConnected()
    self.state = "connected"
    self.connect_started = nil
    self.reconnect_delay = 1
    self.last_error_message = nil
    self:_reportState("connected", _("Subtitle Sync connected."))

    local ok, err = self.protocol:queueCommand(self.generation, "get_state")
    if not ok then
        self:_reportError("command_queue", err.message)
    end
    self:_schedulePoll()
end

function SubtitleSyncConnection:_tryConnect()
    local ok, err = self.socket:connect(self.host, self.port)
    if ok or alreadyConnected(err) then
        self:_markConnected()
        return
    end
    if connectInProgress(err) and self.now() - self.connect_started < self.connect_timeout then
        self:_schedulePoll()
        return
    end
    self:_scheduleReconnect(err or _("Connection timed out."))
end

function SubtitleSyncConnection:_beginConnect(is_reconnect)
    if not self:_isActive() or self.suspended then return end
    if self.state == "connecting" or self.state == "connected" then return end
    self:_cancelReconnect()
    self:_closeSocket()

    if not self.network_manager:isConnected() then
        self.state = "waiting_network"
        self.network_manager:runWhenConnected(self.network_ready_task)
        return
    end

    self.state = "connecting"
    if not is_reconnect then
        self:_reportState("connecting", _("Connecting to Subtitle Sync…"))
    end
    local client, socket_err = self.socket_module.tcp()
    if not client then
        self:_scheduleReconnect(socket_err or _("Could not create a TCP socket."))
        return
    end
    self.socket = client
    self.socket:settimeout(0)
    self.connect_started = self.now()
    self:_tryConnect()
end

function SubtitleSyncConnection:_dispatchEvent(event)
    local owner = self:_owner()
    if owner and owner.onSubtitleSyncServerEvent then
        owner:onSubtitleSyncServerEvent(event)
    elseif event.type == "sync" and self.session:recordSync(self.generation, event) then
        logger.dbg("SubtitleSyncConnection: retained sync during document handoff")
    else
        logger.dbg("SubtitleSyncConnection: received", event.type)
    end
end

function SubtitleSyncConnection:_handleProtocolData(data)
    local events, errors, fatal = self.protocol:feed(data)
    for error_index = 1, #errors do
        local err = errors[error_index]
        logger.warn("SubtitleSyncConnection: protocol error:", err.code, err.message)
        self:_reportError("protocol_" .. err.code,
            T(_("Subtitle Sync protocol error: %1"), err.message))
    end
    for _, event in ipairs(events) do
        self:_dispatchEvent(event)
    end
    if fatal then
        self:_scheduleReconnect(_("The server sent an oversized message."))
        return false
    end
    return true
end

function SubtitleSyncConnection:_flushOutgoing()
    for _ = 1, self.max_io_per_poll do
        local data = self.protocol:peekOutgoing(self.generation)
        if not data then return true end

        local sent, err, last = self.socket:send(data, self.send_offset)
        local last_sent = sent or last
        if last_sent and last_sent >= self.send_offset then
            self.send_offset = last_sent + 1
        end
        if self.send_offset > #data then
            self.protocol:popOutgoing(self.generation)
            self.send_offset = 1
        elseif err == "timeout" then
            return true
        elseif err then
            self:_scheduleReconnect(err)
            return false
        else
            return true
        end
    end
    return true
end

function SubtitleSyncConnection:_readIncoming()
    for _ = 1, self.max_io_per_poll do
        local data, err, partial = self.socket:receive(8192)
        local received = data or partial
        if received and received ~= "" then
            if not self:_handleProtocolData(received) then return false end
        end
        if err == "timeout" then return true end
        if err then
            self:_scheduleReconnect(err)
            return false
        end
        if not data then return true end
    end
    return true
end

function SubtitleSyncConnection:_poll()
    if not self:_isActive() or self.suspended then return end
    if self.state == "connecting" then
        self:_tryConnect()
        return
    end
    if self.state ~= "connected" then return end

    if not self:_flushOutgoing() then return end
    if not self:_readIncoming() then return end
    self:_schedulePoll()
end

function SubtitleSyncConnection:start()
    if self.running then return end
    self.running = true
    self.suspended = false
    self:_reportState("connecting", _("Connecting to Subtitle Sync…"))
    if self.network_manager:isConnected() then
        self:_beginConnect(false)
    else
        self.state = "waiting_network"
        self.network_manager:runWhenConnected(self.network_ready_task)
    end
end

function SubtitleSyncConnection:queueCommand(command, argument, flush_immediately)
    if not self:_isActive() then return nil, "connection is not active" end
    local ok, err = self.protocol:queueCommand(self.generation, command, argument)
    if not ok then return nil, err.message end
    if self.state == "connected" then
        -- Dictionary lookup may block the UI loop: try sending before it starts.
        -- The socket is nonblocking; partial writes still finish in the poll loop.
        if flush_immediately and not self:_flushOutgoing() then
            return nil, "could not flush command"
        end
        self:_schedulePoll()
    end
    return true
end

function SubtitleSyncConnection:ownerChanged()
    if not self:_isActive() then return end
    if self.last_error_message then
        local error_text = T(_("Could not connect to Subtitle Sync at %1:%2: %3"),
            self.host, self.port, self.last_error_message)
        self:_reportError("connection", error_text)
    end
    if self.state == "connected" then
        self:_reportState("connected", _("Subtitle Sync connected."))
    elseif self.state == "reconnecting" then
        self:_reportState("reconnecting", _("Subtitle Sync disconnected. Reconnecting…"))
    elseif self.state == "connecting" or self.state == "waiting_network" then
        self:_reportState("connecting", _("Connecting to Subtitle Sync…"))
    end
end

function SubtitleSyncConnection:onNetworkDisconnected()
    if not self:_isActive() then return end
    self:_cancelPoll()
    self:_cancelReconnect()
    self:_closeSocket()
    self.state = "waiting_network"
end

function SubtitleSyncConnection:onNetworkConnected()
    if not self:_isActive() or self.suspended then return end
    self:_cancelReconnect()
    self:_beginConnect(false)
end

function SubtitleSyncConnection:onSuspend()
    if not self:_isActive() then return end
    self.suspended = true
    self:_cancelPoll()
    self:_cancelReconnect()
    self:_closeSocket()
    self.state = "suspended"
end

function SubtitleSyncConnection:onResume()
    if not self:_isActive() then return end
    self.suspended = false
    self.state = "waiting_network"
    if self.network_manager:isConnected() then
        self:_beginConnect(false)
    else
        self.network_manager:runWhenConnected(self.network_ready_task)
    end
end

function SubtitleSyncConnection:stop()
    if not self.running then return end
    self.running = false
    self.suspended = false
    self:_cancelPoll()
    self:_cancelReconnect()
    self:_closeSocket()
    self.state = "stopped"
end

return SubtitleSyncConnection
