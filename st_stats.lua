-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Measures reading time in books downloaded through this plugin and sends it
-- to a Storyteller server that takes reading sessions (fork servers that
-- advertise "stats" in their capabilities; see Storyteller's
-- docs/reading-stats-sync.md). An upstream server sees no new requests
-- beyond the capabilities check.
--
-- Time is counted the way KOReader's own statistics plugin counts it: the
-- time between page turns, with at most MAX_PAGE_SECONDS per page, so a book
-- left open on the table doesn't add hours. A pause longer than
-- SESSION_BREAK_SECONDS ends the session and the next page turn starts a new
-- one. Finished sessions wait in an outbox in the plugin's settings until the
-- server has them; a resend is harmless because the server keys each session
-- by its id.

local NetworkMgr = require("ui/network/manager")

local Model = require("st_annotation_model")

local MAX_PAGE_SECONDS = 120
local SESSION_BREAK_SECONDS = 10 * 60
-- Sessions shorter than this are page flicks, not reading
local MIN_SESSION_SECONDS = 30
local MAX_OUTBOX = 1000
local MAX_BATCH = 200
local OUTBOX_SETTING = "stats_outbox"

local Stats = {
    MAX_PAGE_SECONDS = MAX_PAGE_SECONDS,
    SESSION_BREAK_SECONDS = SESSION_BREAK_SECONDS,
    MIN_SESSION_SECONDS = MIN_SESSION_SECONDS,
    MAX_OUTBOX = MAX_OUTBOX,
}

-- Model: plain functions on plain tables, so tests need no KOReader ---------

-- Minutes east of UTC at a moment, from the device's own clock settings.
function Stats.utcOffset(now)
    local localTime = os.date("*t", now)
    local utc = os.date("!*t", now)
    utc.isdst = localTime.isdst
    return math.floor(os.difftime(os.time(localTime), os.time(utc)) / 60 + 0.5)
end

function Stats.newSession(book, format, now, progression, uuid)
    return {
        uuid = uuid or Model.newUuid(),
        book = book,
        format = format == "readaloud" and "readaloud" or "ebook",
        started = now,
        last = now,
        seconds = 0,
        pages = 0,
        start_progression = progression,
        end_progression = progression,
        utc_offset = Stats.utcOffset(now),
    }
end

-- Counts the time since the last page turn, capped per page. Returns false
-- when the pause was long enough that the session should end first.
function Stats.turn(session, now, progression)
    local gap = now - session.last
    if gap > SESSION_BREAK_SECONDS then return false end
    if gap > 0 then
        session.seconds = session.seconds + math.min(gap, MAX_PAGE_SECONDS)
    end
    session.last = math.max(session.last, now)
    session.pages = session.pages + 1
    if progression ~= nil then session.end_progression = progression end
    return true
end

-- Closes a session at `now`, counting the time on the last page (capped).
-- Returns what the server takes, or nil for a session too short to keep.
function Stats.finish(session, now, device)
    local gap = math.max(0, (now or session.last) - session.last)
    if gap <= SESSION_BREAK_SECONDS then
        session.seconds = session.seconds + math.min(gap, MAX_PAGE_SECONDS)
        session.last = session.last + math.min(gap, MAX_PAGE_SECONDS)
    end
    if session.seconds < MIN_SESSION_SECONDS then return nil end
    local function progression(value)
        if type(value) ~= "number" then return nil end
        return math.max(0, math.min(1, value))
    end
    return {
        uuid = session.uuid,
        book = session.book,
        kind = "read",
        format = session.format,
        device = device,
        started = Model.epochToIso(session.started),
        ended = Model.epochToIso(math.max(session.last, session.started)),
        seconds = session.seconds,
        utcOffset = session.utc_offset,
        startProgression = progression(session.start_progression),
        endProgression = progression(session.end_progression),
        pages = session.pages,
    }
end

-- Adds a finished session to the outbox, dropping the oldest past the cap.
function Stats.enqueue(outbox, doc)
    outbox[#outbox + 1] = doc
    while #outbox > MAX_OUTBOX do table.remove(outbox, 1) end
    return outbox
end

-- Removes the sessions the server answered for. A rejected session is
-- dropped too: sending it again would only be rejected again.
function Stats.applyResults(outbox, batch, results)
    local done = {}
    local accepted, rejected = 0, 0
    for i, doc in ipairs(batch) do
        local result = type(results) == "table" and results[i]
        local status = type(result) == "table" and result.status
        if status == "created" or status == "updated" or status == "unchanged" then
            done[doc.uuid] = true
            accepted = accepted + 1
        elseif status == "rejected" then
            done[doc.uuid] = true
            rejected = rejected + 1
        end
    end
    local kept = {}
    for _, doc in ipairs(outbox) do
        if not done[doc.uuid] then kept[#kept + 1] = doc end
    end
    return kept, accepted, rejected
end

-- Plugin side ----------------------------------------------------------------

function Stats:new(plugin)
    local obj = {
        plugin = plugin,
        session = nil,
        supported = {},
        clock = os.time,
    }
    setmetatable(obj, { __index = self })
    return obj
end

function Stats:enabled()
    local config = self.plugin.config
    return config:isLoggedIn() and config:get("stats_enabled", true) ~= false
end

function Stats:outbox()
    local saved = self.plugin.config:get(OUTBOX_SETTING)
    return type(saved) == "table" and saved or {}
end

function Stats:saveOutbox(outbox)
    self.plugin.config:set(OUTBOX_SETTING, outbox)
end

function Stats:progression()
    local document = self.plugin.ui and self.plugin.ui.document
    if not document then return nil end
    local ok, page, count = pcall(function()
        return document:getCurrentPage(), document:getPageCount()
    end)
    if ok and tonumber(page) and tonumber(count) and count > 0 then
        return math.max(0, math.min(1, (page - 1) / count))
    end
    return nil
end

-- The open book's Storyteller id and format, or nil for other books.
function Stats:book()
    if not self:enabled() then return nil end
    local sidecar = self.plugin.sync:validateSidecar(true)
    if not sidecar or not sidecar.book_uuid then return nil end
    return sidecar.book_uuid, sidecar.format
end

function Stats:start()
    self:stop()
    local book, format = self:book()
    if not book then return end
    self.session = Stats.newSession(book, format, self.clock(), self:progression())
end

-- Ends the open session, if any, and keeps it for the next send.
function Stats:stop()
    local session = self.session
    self.session = nil
    if not session then return end
    local device = self.plugin.annotations and self.plugin.annotations:device()
        or { id = "urn:uuid:" .. Model.newUuid(), name = "KOReader" }
    local doc = Stats.finish(session, self.clock(), device)
    if doc then self:saveOutbox(Stats.enqueue(self:outbox(), doc)) end
end

function Stats:onPageUpdate()
    if not self.session then return end
    local now = self.clock()
    if not Stats.turn(self.session, now, self:progression()) then
        -- A long pause: close what was read before it and start again here.
        local book, format = self.session.book, self.session.format
        self:stop()
        self.session = Stats.newSession(book, format, now, self:progression())
    end
end

function Stats:serverSupports()
    local server = self.plugin.config:get("server_url")
    if self.supported[server] ~= nil then return self.supported[server] end
    local result = self.plugin.api:getCapabilities()
    if not result.ok then
        self.plugin.log:warn("stats_capabilities_failed", { kind = result.kind, status = result.status })
        return nil -- unknown: try again next time
    end
    local stats = type(result.data) == "table" and result.data.stats
    local supported = type(stats) == "table" and (tonumber(stats.version) or 0) >= 1
    self.supported[server] = supported
    return supported
end

-- Runs inside an Async task: the HTTP calls run in a child process.
function Stats:run()
    local api, log = self.plugin.api, self.plugin.log
    local summary = { sent = 0, rejected = 0 }
    local supported = self:serverSupports()
    if supported ~= true then
        summary.kind = supported == false and "unsupported" or "offline"
        return summary
    end
    while true do
        local outbox = self:outbox()
        if #outbox == 0 then break end
        local batch = {}
        for i = 1, math.min(#outbox, MAX_BATCH) do batch[i] = outbox[i] end
        local result = api:putReadingSessions(batch)
        if not result.ok or type(result.data) ~= "table" then
            log:warn("stats_push_failed", { kind = result.kind, status = result.status })
            summary.kind = result.kind == "not_authenticated" and "auth" or "push_failed"
            return summary
        end
        -- Read again: a session may have finished while the request ran.
        local kept, accepted, rejected = Stats.applyResults(self:outbox(), batch, result.data.results)
        self:saveOutbox(kept)
        summary.sent = summary.sent + accepted
        summary.rejected = summary.rejected + rejected
        if accepted + rejected == 0 then break end
    end
    summary.kind = "ok"
    return summary
end

function Stats:send()
    if not self:enabled() or #self:outbox() == 0 then return end
    if not NetworkMgr:isConnected() then return end
    local summary
    self.plugin.api:run(function() summary = self:run() end, {
        owner = self,
        key = "stats",
        finished = function()
            if summary and summary.kind ~= "ok" and summary.kind ~= "unsupported" then
                self.plugin.log:info("stats_send_incomplete", { kind = summary.kind })
            end
        end,
    })
end

function Stats:onReaderReady()
    self:start()
    self:send()
end

function Stats:onCloseDocument()
    self:stop()
    self:send()
end

function Stats:onSuspend()
    self:stop()
end

function Stats:onResume()
    if self.plugin:isDocumentOpen() then self:start() end
end

function Stats:onNetworkConnected()
    self:send()
end

return Stats
