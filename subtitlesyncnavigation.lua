local Event = require("ui/event")
local htmlparser = require("htmlparser")

local SubtitleSyncNavigation = {}
SubtitleSyncNavigation.__index = SubtitleSyncNavigation

SubtitleSyncNavigation.PARSER_LIMIT = 100000

local function readFile(path)
    local handle, err = io.open(path, "rb")
    if not handle then return nil, err end
    local contents = handle:read("*a")
    handle:close()
    return contents
end

local function parseIndex(value)
    if type(value) ~= "string" or not value:match("^%d+$") then return nil end
    local index = tonumber(value)
    if not index or index ~= math.floor(index) or tostring(index) ~= value then return nil end
    return index
end

function SubtitleSyncNavigation:new(options)
    options = options or {}
    local navigation = setmetatable({
        document = assert(options.document),
        file = assert(options.file),
        parser = options.parser or htmlparser,
        parser_limit = options.parser_limit or self.PARSER_LIMIT,
    }, self)
    navigation.get_current_page = options.get_current_page or function()
        if options.reader_ui then return options.reader_ui:getCurrentPage() end
        if navigation.document.getCurrentPage then
            return navigation.document:getCurrentPage()
        end
    end
    navigation.navigate_to = options.navigate_to or function(xpointer)
        assert(options.reader_ui):handleEvent(Event:new("GotoXPointer", xpointer))
    end
    return navigation
end

function SubtitleSyncNavigation:discover()
    local contents, read_err = readFile(self.file)
    if not contents then return nil, read_err or "could not read subtitle document" end

    local parsed, root = pcall(self.parser.parse, contents, self.parser_limit)
    if not parsed then return nil, tostring(root) end
    local nodes = root:select("[data-index]")
    if #nodes == 0 then return nil, "subtitle document contains no cues" end

    local cache = {
        cues = {},
        by_index = {},
        locations_valid = false,
    }
    local seen_anchors = {}
    for _, node in ipairs(nodes) do
        local raw_index = node.attributes["data-index"]
        local index = parseIndex(raw_index)
        if index == nil then
            return nil, "subtitle data-index must be a canonical non-negative integer"
        end
        if cache.by_index[index] then
            return nil, "subtitle document contains a duplicate data-index"
        end

        local expected_id = "subtitle-" .. raw_index
        local anchor_id = node.attributes.id
        if anchor_id ~= expected_id then
            return nil, "subtitle id and data-index disagree"
        end
        local anchor = "#" .. anchor_id
        if seen_anchors[anchor] then
            return nil, "subtitle document contains a duplicate anchor"
        end
        if not self.document:isXPointerInDocument(anchor) then
            return nil, "subtitle anchor is missing from the rendered document"
        end
        local xpointer = self.document:getNormalizedXPointer(anchor)
        if not xpointer then
            return nil, "subtitle anchor could not be normalized"
        end

        local cue = {
            index = index,
            order = #cache.cues + 1,
            anchor = anchor,
            anchor_xpointer = xpointer,
            xpointer = xpointer,
        }
        table.insert(cache.cues, cue)
        cache.by_index[index] = cue
        seen_anchors[anchor] = true
    end
    return cache
end

function SubtitleSyncNavigation:getAdjacentCue(cache, subtitle_index, direction)
    if not cache or (direction ~= -1 and direction ~= 1) then return nil end
    local cue = cache.by_index[subtitle_index]
    if not cue then return nil end
    return cache.cues[cue.order + direction]
end

function SubtitleSyncNavigation:resolveLocations(cache)
    for cue_number, cue in ipairs(cache.cues) do
        if not self.document:isXPointerInDocument(cue.anchor_xpointer) then
            cache.locations_valid = false
            return nil, "subtitle anchor is no longer available after layout"
        end

        -- An id on a block resolves to the block boundary. When CREngine moves
        -- an indivisible cue to the next page, that boundary may remain on the
        -- preceding page. Use the first rendered character as the navigation
        -- target so the cached page and GotoXPointer both refer to the page on
        -- which the cue is actually visible.
        local xpointer = cue.anchor_xpointer
        if self.document.getNextVisibleChar then
            local candidate = self.document:getNextVisibleChar(cue.anchor_xpointer)
            local next_cue = cache.cues[cue_number + 1]
            local before_next = not next_cue
            if candidate and next_cue and self.document.compareXPointers then
                before_next = self.document:compareXPointers(
                    candidate, next_cue.anchor_xpointer) == 1
            end
            if candidate
                    and before_next
                    and self.document:isXPointerInDocument(candidate) then
                xpointer = candidate
            end
        end
        cue.xpointer = xpointer
        cue.page = self.document:getPageFromXPointer(cue.xpointer)
        cue.position = self.document:getPosFromXPointer(cue.xpointer)

        local next_cue = cache.cues[cue_number + 1]
        if next_cue then
            cue.end_xpointer = self.document:getPrevVisibleChar(next_cue.anchor_xpointer)
                or cue.xpointer
        else
            -- The last cue has no following anchor to define its end. It is
            -- usually short, so walk visible characters from its start to the
            -- end of the document once when resolving the layout.
            local last_visible = cue.xpointer
            while true do
                local candidate = self.document:getNextVisibleChar(last_visible)
                if not candidate or candidate == last_visible then break end
                last_visible = candidate
            end
            cue.end_xpointer = last_visible
        end
    end
    cache.locations_valid = true
    return true
end

function SubtitleSyncNavigation:invalidateLocations(cache)
    if not cache then return end
    for _, cue in ipairs(cache.cues) do
        cue.page = nil
        cue.position = nil
        cue.end_xpointer = nil
    end
    cache.locations_valid = false
end

function SubtitleSyncNavigation:navigate(cache, subtitle_index)
    if not cache or not cache.locations_valid then
        return nil, "subtitle locations are not ready"
    end
    local cue = cache.by_index[subtitle_index]
    if not cue then return nil, "subtitle index is absent from the document" end
    local current_page = self.get_current_page()
    if cue.page ~= current_page
            and not self.document:isXPointerInCurrentPage(cue.xpointer) then
        self.navigate_to(cue.xpointer)
    end
    return true, cue
end

return SubtitleSyncNavigation
