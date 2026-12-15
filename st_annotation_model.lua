-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Pure bookkeeping for highlight, note and bookmark sync. Nothing here talks
-- to KOReader or the network, so it runs under plain Lua in the tests.
--
-- KOReader keeps no stable id for an annotation, so the plugin keeps its own
-- table in the book's settings, next to KOReader's annotations: one entry per
-- server UUID, holding the key that finds the local item again
-- (creation time + start position), what kind it is and a signature of the
-- fields that sync. Because the table lives in the same settings file as the
-- annotations, deleting a book's settings forgets both, so a removed book
-- never sends deletions.

local Model = {}

Model.STATE_VERSION = 1
Model.MAX_BATCH = 200

local DRAWERS = { lighten = true, underscore = true, strikeout = true, invert = true }
local COLORS = {
    red = true, orange = true, yellow = true, green = true, olive = true,
    cyan = true, blue = true, purple = true, gray = true,
}

local function str(value)
    return type(value) == "string" and value or nil
end

local function nonEmpty(value)
    return type(value) == "string" and value ~= "" and value or nil
end

-- Days from 1970-01-01 to a civil date (proleptic Gregorian), so ISO times in
-- UTC convert without depending on the device's time zone functions.
local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- Epoch seconds for an ISO 8601 time with an offset, or nil.
function Model.isoToEpoch(iso)
    if type(iso) ~= "string" then return nil end
    local y, mo, d, h, mi, s, rest = iso:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
    if not y then return nil end
    rest = rest:gsub("^%.%d+", "")
    local offset = 0
    if rest ~= "Z" and rest ~= "z" then
        local sign, oh, om = rest:match("^([%+%-])(%d%d):?(%d%d)$")
        if not sign then return nil end
        offset = (tonumber(oh) * 60 + tonumber(om)) * 60
        if sign == "-" then offset = -offset end
    end
    local days = daysFromCivil(tonumber(y), tonumber(mo), tonumber(d))
    return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s) - offset
end

function Model.epochToIso(epoch)
    return os.date("!%Y-%m-%dT%H:%M:%S.000Z", math.floor(epoch))
end

--- KOReader's "YYYY-MM-DD HH:MM:SS" (device local time) to ISO UTC.
function Model.localToIso(datetime)
    if type(datetime) ~= "string" then return nil end
    local y, mo, d, h, mi, s = datetime:match("^(%d+)%-(%d+)%-(%d+) (%d+):(%d+):(%d+)")
    if not y then return nil end
    local epoch = os.time{
        year = tonumber(y), month = tonumber(mo), day = tonumber(d),
        hour = tonumber(h), min = tonumber(mi), sec = tonumber(s),
    }
    return epoch and Model.epochToIso(epoch) or nil
end

--- ISO time to KOReader's local "YYYY-MM-DD HH:MM:SS".
function Model.isoToLocal(iso)
    local epoch = Model.isoToEpoch(iso)
    return epoch and os.date("%Y-%m-%d %H:%M:%S", epoch) or nil
end

function Model.nowIso()
    return Model.epochToIso(os.time())
end

local uuid_counter = 0
--- A random version 4 UUID. Uses /dev/urandom when the device has it.
function Model.newUuid(random_bytes)
    local bytes = random_bytes
    if not bytes then
        local f = io.open("/dev/urandom", "rb")
        if f then
            bytes = f:read(16)
            f:close()
        end
    end
    local b = {}
    if type(bytes) == "string" and #bytes == 16 then
        for i = 1, 16 do b[i] = bytes:byte(i) end
    else
        uuid_counter = uuid_counter + 1
        math.randomseed(os.time() + uuid_counter * 7919 + math.floor((os.clock() * 1e6) % 1e6))
        for i = 1, 16 do b[i] = math.random(0, 255) end
    end
    b[7] = (b[7] % 16) + 0x40
    b[9] = (b[9] % 64) + 0x80
    local hex = {}
    for i = 1, 16 do hex[i] = string.format("%02x", b[i]) end
    local h = table.concat(hex)
    return h:sub(1, 8) .. "-" .. h:sub(9, 12) .. "-" .. h:sub(13, 16) .. "-" .. h:sub(17, 20) .. "-" .. h:sub(21, 32)
end

--- Highlights carry a drawer and pos0/pos1; bookmarks only a page.
function Model.itemKind(item)
    if item.drawer or item.pos0 then
        return nonEmpty(item.note) and "note" or "highlight"
    end
    return "bookmark"
end

--- Rolling (EPUB) items only: their positions are xpointer strings.
function Model.isSyncable(item)
    if type(item) ~= "table" or type(item.datetime) ~= "string" then return false end
    if item.pos0 ~= nil or item.pos1 ~= nil then
        return type(item.pos0) == "string" and type(item.pos1) == "string"
    end
    return type(item.page) == "string"
end

function Model.itemKey(item)
    return item.datetime .. "|" .. (item.pos0 or item.page or "")
end

function Model.signature(item)
    return table.concat({
        str(item.text) or "", str(item.note) or "", str(item.color) or "",
        str(item.drawer) or "", str(item.pos0) or "", str(item.pos1) or "",
        str(item.page) or "",
    }, "\31")
end

--- A fresh state, or the saved one if it belongs to this book, server and user.
-- A state from another server keeps its UUIDs but sends everything again.
function Model.loadState(saved, book, server, user)
    if type(saved) ~= "table" or saved.version ~= Model.STATE_VERSION or type(saved.entries) ~= "table" then
        return { version = Model.STATE_VERSION, book = book, server = server, user = user, cursor = "0", entries = {} }
    end
    if saved.book ~= book or saved.server ~= server or saved.user ~= user then
        for _, entry in pairs(saved.entries) do entry.synced = false end
        saved.book, saved.server, saved.user, saved.cursor = book, server, user, "0"
    end
    saved.cursor = type(saved.cursor) == "string" and saved.cursor or "0"
    return saved
end

--- uuid by key, for the live entries.
function Model.keyIndex(state)
    local index = {}
    for uuid, entry in pairs(state.entries) do
        if not entry.deleted then index[entry.key] = uuid end
    end
    return index
end

--- Compares KOReader's annotations with the state and records what changed:
-- new items get a UUID, edited ones a new signature, missing ones a deletion.
-- Returns the number of entries that now need sending.
function Model.refresh(state, items, now_iso, uuid_fn)
    uuid_fn = uuid_fn or Model.newUuid
    local by_key = Model.keyIndex(state)
    local seen = {}
    for _, item in ipairs(items) do
        if Model.isSyncable(item) then
            local key = Model.itemKey(item)
            seen[key] = true
            local uuid = by_key[key]
            local sig = Model.signature(item)
            if not uuid then
                uuid = uuid_fn()
                state.entries[uuid] = {
                    key = key,
                    kind = Model.itemKind(item),
                    created = Model.localToIso(item.datetime) or now_iso,
                    modified = Model.localToIso(item.datetime_updated or item.datetime) or now_iso,
                    sig = sig,
                    synced = false,
                }
                by_key[key] = uuid
            else
                local entry = state.entries[uuid]
                if entry.sig ~= sig then
                    entry.sig = sig
                    entry.kind = Model.itemKind(item)
                    -- KOReader doesn't always stamp an edit, so the time this
                    -- plugin noticed it is the edit time the server compares.
                    entry.modified = now_iso
                    entry.synced = false
                end
            end
        end
    end
    for _, entry in pairs(state.entries) do
        if not entry.deleted and not seen[entry.key] then
            entry.deleted = now_iso
            entry.modified = now_iso
            entry.synced = false
        end
    end
    local pending = 0
    for _, entry in pairs(state.entries) do
        if not entry.synced then pending = pending + 1 end
    end
    return pending
end

--- The documents to send. `describe(item)` gives the item's references,
-- progression and chapter from the open book; `items_by_key` finds items.
function Model.outgoing(state, items_by_key, ctx)
    local docs = {}
    for uuid, entry in pairs(state.entries) do
        if not entry.synced then
            local doc = {
                uuid = uuid,
                book = state.book,
                kind = entry.kind,
                format = ctx.format,
                created = entry.created,
                modified = entry.modified,
                device = ctx.device,
            }
            if entry.deleted then
                doc.deleted = entry.deleted
                docs[#docs + 1] = doc
            else
                local item = items_by_key[entry.key]
                if item then
                    local place = ctx.describe(item) or {}
                    -- A bookmark's text is KOReader's label for it ("in
                    -- <chapter>"), not a passage of the book: sending it as
                    -- the quote would stop the server from placing it.
                    if entry.kind ~= "bookmark" then doc.quote = nonEmpty(item.text) end
                    doc.note = nonEmpty(item.note)
                    doc.chapter = nonEmpty(item.chapter)
                    doc.color = nonEmpty(item.color)
                    doc.style = nonEmpty(item.drawer)
                    doc.progression = place.progression
                    doc.references = place.references
                    -- The server needs a passage, a place or both; a bookmark
                    -- the book can't place yet waits for the next sync.
                    if doc.references or doc.progression or doc.quote then
                        docs[#docs + 1] = doc
                    end
                end
            end
        end
    end
    table.sort(docs, function(a, b) return a.modified < b.modified end)
    return docs
end

--- Records the server's answer to one sent batch. `sent` maps uuid to the
-- signature (or deletion time) that was sent, so an edit made while the
-- request ran still goes out next time.
function Model.applyResults(state, sent, results)
    local accepted, rejected = 0, 0
    for _, result in ipairs(results or {}) do
        local entry = state.entries[result.uuid]
        if entry and sent[result.uuid] ~= nil then
            local unchanged = (entry.deleted or entry.sig) == sent[result.uuid]
            if result.status == "rejected" then
                rejected = rejected + 1
                -- Don't resend a rejected item until it changes again.
                if unchanged then entry.synced = true end
            elseif unchanged then
                accepted = accepted + 1
                entry.synced = true
                if entry.deleted then state.entries[result.uuid] = nil end
            end
        end
    end
    return accepted, rejected
end

function Model.sentMarks(state, docs)
    local sent = {}
    for _, doc in ipairs(docs) do
        local entry = state.entries[doc.uuid]
        sent[doc.uuid] = entry.deleted or entry.sig
    end
    return sent
end

--- The crengine xpointer in a list of references, if any.
function Model.crengineFrom(references)
    if type(references) ~= "table" then return nil end
    for _, ref in ipairs(references) do
        if type(ref) == "string" then
            local xp = ref:match("#crengine%((.+)%)$")
            if xp then return xp end
            -- A bare crengine path is accepted too.
            xp = ref:match("#(/body/DocFragment.*)$")
            if xp then return xp end
        end
    end
    return nil
end

--- What KOReader should show for a server annotation: drawer and colour
-- names KOReader knows, the rest left to its defaults.
function Model.localFields(remote)
    local fields = {
        note = nonEmpty(remote.note),
        text = nonEmpty(remote.quote),
        chapter = nonEmpty(remote.chapter),
    }
    if remote.kind ~= "bookmark" then
        local style = str(remote.style)
        fields.drawer = style and DRAWERS[style] and style or "lighten"
        local color = str(remote.color) and remote.color:lower()
        fields.color = color and COLORS[color] and color or nil
    end
    return fields
end

--- Decides what each server annotation means for this device:
-- { op = "remove" | "update" | "add" | "skip", uuid, remote, key, fields }.
-- Local edits not sent yet win here; they go to the server next.
function Model.planPull(state, items_by_key, remotes)
    local plan = {}
    for _, remote in ipairs(remotes or {}) do
        local uuid = type(remote) == "table" and str(remote.uuid)
        if uuid and remote.book == state.book then
            local entry = state.entries[uuid]
            if remote.deleted then
                if entry then
                    plan[#plan + 1] = { op = "remove", uuid = uuid, key = entry.key }
                end
            elseif entry then
                if entry.synced and not entry.deleted then
                    local item = items_by_key[entry.key]
                    if item then
                        local fields = Model.localFields(remote)
                        local changed = {}
                        local any = false
                        for _, name in ipairs({ "note", "color", "drawer" }) do
                            if remote.kind ~= "bookmark" or name == "note" then
                                if fields[name] ~= nonEmpty(item[name]) then
                                    changed[name] = fields[name] or false
                                    any = true
                                end
                            end
                        end
                        if any then
                            plan[#plan + 1] = { op = "update", uuid = uuid, key = entry.key, fields = changed }
                        end
                    end
                end
            else
                plan[#plan + 1] = { op = "add", uuid = uuid, remote = remote }
            end
        end
    end
    return plan
end

return Model
