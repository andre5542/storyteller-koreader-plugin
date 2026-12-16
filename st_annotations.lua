-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Syncs KOReader highlights, notes and bookmarks with a Storyteller server
-- that has the annotation API (see st_annotation_model.lua for the
-- bookkeeping). Only books downloaded through this plugin take part, and only
-- when the server says it supports annotations, so an upstream server sees
-- no new requests beyond the capabilities check.

local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local Epub = require("st_epub")
local Model = require("st_annotation_model")

local SETTING = "storyteller_annotations"
local EDIT_DELAY_SECONDS = 10
local OPEN_DELAY_SECONDS = 3
local PULL_LIMIT = 200
local MAX_PULL_PAGES = 25

local Annotations = {}

function Annotations:new(plugin)
    local obj = {
        plugin = plugin,
        state = nil,
        filepath = nil,
        format = nil,
        supported = {},
        applying = false,
        scheduled = nil,
        rerun = false,
    }
    setmetatable(obj, { __index = self })
    return obj
end

local function show(text)
    UIManager:show(InfoMessage:new{ text = text })
end

function Annotations:enabled()
    local config = self.plugin.config
    return config:isLoggedIn() and config:get("annotations_enabled", true) ~= false
end

-- KOReader's annotation list for an open EPUB, or nil (older KOReader
-- versions without ReaderAnnotation, or page-based documents).
function Annotations:list()
    local ui = self.plugin.ui
    if not ui or not ui.document or not ui.annotation or type(ui.annotation.annotations) ~= "table" then
        return nil
    end
    if ui.document.info and ui.document.info.has_pages then return nil end
    return ui.annotation.annotations
end

local function byKey(list)
    local items = {}
    for _, item in ipairs(list or {}) do
        if Model.isSyncable(item) then items[Model.itemKey(item)] = item end
    end
    return items
end

function Annotations:documentFile()
    return self.plugin.sync:documentFile()
end

-- Loads (or reloads) the state for the open book. Returns the sidecar.
function Annotations:prepare()
    if not self:enabled() or not self:list() then return nil end
    local sidecar = self.plugin.sync:validateSidecar(true)
    if not sidecar then return nil end
    local filepath = self:documentFile()
    if not self.state or self.filepath ~= filepath or self.state.book ~= sidecar.book_uuid then
        local doc_settings = self.plugin.ui.doc_settings
        local saved = doc_settings and doc_settings:readSetting(SETTING)
        local config = self.plugin.config
        self.state = Model.loadState(saved, sidecar.book_uuid, config:get("server_url"), config:get("user_id"))
        self.filepath = filepath
    end
    self.format = sidecar.format
    return sidecar
end

function Annotations:saveState()
    local ui = self.plugin.ui
    if self.state and ui and ui.doc_settings and self:documentFile() == self.filepath then
        ui.doc_settings:saveSetting(SETTING, self.state)
    end
end

function Annotations:refresh()
    local list = self:list()
    if not list or not self.state then return 0 end
    local pending = Model.refresh(self.state, list, Model.nowIso())
    self:saveState()
    return pending
end

function Annotations:device()
    local config = self.plugin.config
    local id = config:get("annotation_device_id")
    if type(id) ~= "string" or id == "" then
        id = Model.newUuid()
        config:set("annotation_device_id", id)
    end
    local ok, Device = pcall(require, "device")
    local model = ok and type(Device) == "table" and Device.model
    return {
        id = "urn:uuid:" .. id,
        name = model and ("KOReader (" .. tostring(model) .. ")") or "KOReader",
    }
end

-- Where an item sits in the book, in the forms the server reads.
function Annotations:describe(item)
    local document = self.plugin.ui.document
    local start_xp = item.pos0 or item.page
    local place = {}
    local ok_page, page, count = pcall(function()
        return document:getPageFromXPointer(start_xp), document:getPageCount()
    end)
    if ok_page and tonumber(page) and tonumber(count) and count > 0 then
        place.progression = math.max(0, math.min(1, (page - 1) / count))
    end
    local ok_loc, locator = pcall(function()
        return Epub:xpointerToLocator(document, start_xp, place.progression or 0, nil)
    end)
    local href = ok_loc and type(locator) == "table" and locator.href
    if type(href) == "string" and href ~= "" then
        place.references = { start = { href .. "#crengine(" .. start_xp .. ")" } }
        if item.pos1 then
            place.references["end"] = { href .. "#crengine(" .. item.pos1 .. ")" }
        end
    end
    return place
end

function Annotations:outgoing()
    local list = self:list()
    if not list or not self.state then return {} end
    return Model.outgoing(self.state, byKey(list), {
        format = self.format,
        device = self:device(),
        describe = function(item) return self:describe(item) end,
    })
end

function Annotations:inDocument(xpointer)
    if type(xpointer) ~= "string" then return false end
    local document = self.plugin.ui.document
    if not document.isXPointerInDocument then return true end
    local ok, inside = pcall(function() return document:isXPointerInDocument(xpointer) end)
    return not ok or inside == true
end

-- A new KOReader item for a server annotation, or nil if this copy of the
-- book has no place for it.
function Annotations:place(remote)
    local locations = type(remote.locations) == "table" and remote.locations[self.format]
    local start_xp = type(locations) == "table" and Model.crengineFrom(locations.start)
    local end_xp = type(locations) == "table" and Model.crengineFrom(locations["end"])
    if not start_xp and remote.format == self.format and type(remote.references) == "table" then
        start_xp = Model.crengineFrom(remote.references.start)
        end_xp = Model.crengineFrom(remote.references["end"])
    end
    if not self:inDocument(start_xp) then start_xp = nil end
    if remote.kind == "bookmark" then
        if not start_xp and tonumber(remote.progression) then
            local ok, xp = pcall(function()
                return Epub:totalProgressionToXPointer(self.plugin.ui.document, tonumber(remote.progression))
            end)
            if ok and self:inDocument(xp) then start_xp = xp end
        end
        return start_xp and { page = start_xp } or nil
    end
    if not start_xp or not self:inDocument(end_xp) then return nil end
    return { page = start_xp, pos0 = start_xp, pos1 = end_xp }
end

local function counts(item, sign)
    if not item.drawer then return { item } end
    return {
        item,
        nb_highlights_added = sign,
        nb_notes_added = item.note and sign or nil,
    }
end

function Annotations:applyPlan(plan)
    local ui = self.plugin.ui
    local list = self:list()
    local done = { added = 0, removed = 0, updated = 0, unplaced = 0 }
    if not list or #plan == 0 then return done end
    local function find(key)
        for i, item in ipairs(list) do
            if Model.isSyncable(item) and Model.itemKey(item) == key then return i, item end
        end
    end
    self.applying = true
    local ok, err = pcall(function()
        for _, step in ipairs(plan) do
            if step.op == "remove" then
                local index, item = find(step.key)
                if index then
                    table.remove(list, index)
                    ui:handleEvent(Event:new("AnnotationsModified", counts(item, -1)))
                    done.removed = done.removed + 1
                end
                self.state.entries[step.uuid] = nil
            elseif step.op == "update" then
                local _, item = find(step.key)
                if item then
                    local had_note = item.note ~= nil
                    for name, value in pairs(step.fields) do
                        item[name] = value or nil
                    end
                    local event = { item }
                    if item.drawer and had_note ~= (item.note ~= nil) then
                        event.nb_notes_added = item.note and 1 or -1
                    end
                    ui:handleEvent(Event:new("AnnotationsModified", event))
                    self.state.entries[step.uuid].sig = Model.signature(item)
                    done.updated = done.updated + 1
                end
            elseif step.op == "add" then
                local remote = step.remote
                local item = self:place(remote)
                if item then
                    for name, value in pairs(Model.localFields(remote)) do item[name] = value end
                    ui.annotation:addItem(item)
                    -- addItem stamps the current time; keep the original one.
                    item.datetime = Model.isoToLocal(remote.created) or item.datetime
                    if remote.modified and remote.modified ~= remote.created then
                        item.datetime_updated = Model.isoToLocal(remote.modified)
                    end
                    self.state.entries[remote.uuid] = {
                        key = Model.itemKey(item),
                        kind = remote.kind,
                        created = remote.created,
                        modified = remote.modified or remote.created,
                        sig = Model.signature(item),
                        synced = true,
                    }
                    ui:handleEvent(Event:new("AnnotationsModified", counts(item, 1)))
                    done.added = done.added + 1
                else
                    done.unplaced = done.unplaced + 1
                    self.plugin.log:info("annotation_unplaced", { uuid = remote.uuid, kind = remote.kind })
                end
            end
        end
    end)
    self.applying = false
    if not ok then self.plugin.log:warn("annotation_apply_failed", { error = tostring(err) }) end
    if done.added + done.removed + done.updated > 0 then
        UIManager:setDirty(ui.dialog, "ui")
    end
    return done
end

function Annotations:serverSupports()
    local server = self.plugin.config:get("server_url")
    if self.supported[server] ~= nil then return self.supported[server] end
    local result = self.plugin.api:getCapabilities()
    if not result.ok then
        self.plugin.log:warn("annotation_capabilities_failed", { kind = result.kind, status = result.status })
        return nil -- unknown: try again next time
    end
    local annotations = type(result.data) == "table" and result.data.annotations
    local supported = type(annotations) == "table" and (tonumber(annotations.version) or 0) >= 1
    self.supported[server] = supported
    return supported
end

-- Runs inside an Async task: the HTTP calls run in a child process, the rest
-- here, between them, with the document still open (the task guard checks).
function Annotations:run()
    local api, log = self.plugin.api, self.plugin.log
    local summary = { sent = 0, rejected = 0, added = 0, removed = 0, updated = 0, unplaced = 0 }
    local supported = self:serverSupports()
    if supported ~= true then
        summary.kind = supported == false and "unsupported" or "offline"
        return summary
    end

    self:refresh()
    local docs = self:outgoing()
    for first = 1, #docs, Model.MAX_BATCH do
        local batch = {}
        for i = first, math.min(#docs, first + Model.MAX_BATCH - 1) do batch[#batch + 1] = docs[i] end
        local sent = Model.sentMarks(self.state, batch)
        local result = api:putAnnotations(batch)
        if not result.ok or type(result.data) ~= "table" then
            log:warn("annotation_push_failed", { kind = result.kind, status = result.status })
            summary.kind = result.kind == "not_authenticated" and "auth" or "push_failed"
            return summary
        end
        local accepted, rejected = Model.applyResults(self.state, sent, result.data.results)
        summary.sent = summary.sent + accepted
        summary.rejected = summary.rejected + rejected
        self:saveState()
    end

    for _ = 1, MAX_PULL_PAGES do
        local result = api:getAnnotationChanges(self.state.book, self.state.cursor, PULL_LIMIT)
        if not result.ok or type(result.data) ~= "table" then
            log:warn("annotation_pull_failed", { kind = result.kind, status = result.status })
            summary.kind = "pull_failed"
            return summary
        end
        -- Catch edits made while the request ran, so a remote change never
        -- overwrites one the server hasn't seen.
        self:refresh()
        local plan = Model.planPull(self.state, byKey(self:list()), result.data.annotations)
        local done = self:applyPlan(plan)
        for name, value in pairs(done) do summary[name] = summary[name] + value end
        if result.data.cursor ~= nil then self.state.cursor = tostring(result.data.cursor) end
        self:saveState()
        if not result.data.more then break end
    end
    summary.kind = "ok"
    -- Only what can actually go out counts, so an item the book can't place
    -- doesn't keep the sync looping.
    summary.pending = self:refresh() > 0 and #self:outgoing() or 0
    return summary
end

function Annotations:unschedule()
    if self.scheduled then
        UIManager:unschedule(self.scheduled)
        self.scheduled = nil
    end
end

function Annotations:schedule(delay)
    self:unschedule()
    self.scheduled = function()
        self.scheduled = nil
        self:sync(false)
    end
    UIManager:scheduleIn(delay or EDIT_DELAY_SECONDS, self.scheduled)
end

function Annotations:sync(manual)
    if not self:prepare() then
        if manual then show("Highlights sync only works for books downloaded from Storyteller.") end
        return
    end
    local filepath = self.filepath
    local sync = self.plugin.sync
    local summary
    local function fn() summary = self:run() end
    local options = {
        owner = self,
        key = "annotations",
        guard = function() return not sync.suspended and sync:documentFile() == filepath end,
        finished = function()
            if manual then self:report(summary) end
            if self.rerun or (summary and (summary.pending or 0) > 0) then
                self.rerun = false
                self:schedule()
            end
        end,
    }
    if manual then
        self.plugin.api:whenConnected(fn, options)
        return
    end
    if not NetworkMgr:isConnected() then return end
    -- A sync already running picks this one up when it finishes.
    if not self.plugin.api:run(fn, options) then self.rerun = true end
end

function Annotations:report(summary)
    if not summary then
        show("Failed to sync highlights.")
    elseif summary.kind == "unsupported" then
        show("This Storyteller server doesn't sync highlights yet.")
    elseif summary.kind == "auth" then
        show("Storyteller authentication failed. Please relink device.")
    elseif summary.kind ~= "ok" then
        show("Failed to sync highlights.")
    else
        local received = summary.added + summary.updated + summary.removed
        local text = string.format("Highlights synced. Sent %d, received %d.", summary.sent, received)
        if summary.unplaced > 0 then
            text = text .. string.format(" %d couldn't be placed in this copy of the book.", summary.unplaced)
        end
        show(text)
    end
end

function Annotations:onReaderReady()
    self.state, self.filepath = nil, nil
    if self:prepare() then self:schedule(OPEN_DELAY_SECONDS) end
end

function Annotations:onAnnotationsModified()
    if self.applying or not self.state then return end
    self:schedule(EDIT_DELAY_SECONDS)
end

-- KOReader writes the book's settings right after this, so new items get
-- their UUIDs saved before anything is sent.
function Annotations:onSaveSettings()
    if self.state and self:documentFile() == self.filepath then self:refresh() end
end

function Annotations:onResume()
    if self.state then self:schedule(OPEN_DELAY_SECONDS) end
end

function Annotations:onNetworkConnected()
    if self.state then self:schedule(OPEN_DELAY_SECONDS) end
end

function Annotations:onSuspend()
    self:unschedule()
    require("st_async"):cancel(self)
end

-- Sends what changed since the last sync in the background. The answer isn't
-- recorded (the book's settings are already written); the next open sends
-- the same items again, which the server treats as unchanged.
function Annotations:onCloseDocument()
    self:unschedule()
    require("st_async"):cancel(self)
    local supported = self.state and self.supported[self.plugin.config:get("server_url")]
    local docs = {}
    if supported and self:documentFile() == self.filepath then
        self:refresh()
        docs = self:outgoing()
    end
    self.state, self.filepath = nil, nil
    if #docs == 0 or not NetworkMgr:isConnected() then return end
    local api = self.plugin.api
    api:run(function()
        for first = 1, #docs, Model.MAX_BATCH do
            local batch = {}
            for i = first, math.min(#docs, first + Model.MAX_BATCH - 1) do batch[#batch + 1] = docs[i] end
            local result = api:putAnnotations(batch)
            if not result.ok then return end
        end
    end, { owner = {}, key = "annotations_close" })
end

return Annotations
