-- SPDX-License-Identifier: AGPL-3.0-or-later
-- "Sync highlights for all books": brings highlights, notes and bookmarks
-- made on other devices into every book downloaded through this plugin,
-- without opening the books. The open book is left to the normal sync
-- (st_annotations.lua), which also sends this device's own changes: a closed
-- book can't be measured, so its new local items wait until it is opened.
--
-- Each book's KOReader settings are edited directly. A highlight goes where
-- the server placed it in this copy of the book; one the server couldn't
-- place waits, and the book's cursor stays put so it comes back when the
-- book is opened. KOReader re-reads page numbers and re-sorts the list on
-- the next open because "annotations_externally_modified" is set.

local Model = require("st_annotation_model")

local SETTING = "storyteller_annotations"
local PULL_LIMIT = 200
local MAX_PULL_PAGES = 25
local MAX_FOLDER_DEPTH = 4

local Library = {}

function Library:new(plugin, deps)
    local obj = { plugin = plugin, deps = deps or {} }
    setmetatable(obj, { __index = self })
    return obj
end

local function isEpub(path)
    return type(path) == "string" and path:lower():match("%.epub$") ~= nil
end

-- Book files to look at: the download folder (and its subfolders) and the
-- reading history, which covers books saved to other folders.
function Library:bookFiles()
    if self.deps.bookFiles then return self.deps.bookFiles() end
    local seen, files = {}, {}
    local function add(path)
        if isEpub(path) and not seen[path] then
            seen[path] = true
            files[#files + 1] = path
        end
    end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    local function walk(dir, depth)
        if not ok_lfs or depth > MAX_FOLDER_DEPTH then return end
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".." and not name:match("%.sdr$") then
                local path = dir .. "/" .. name
                local mode = lfs.attributes(path, "mode")
                if mode == "directory" then
                    walk(path, depth + 1)
                elseif mode == "file" then
                    add(path)
                end
            end
        end
    end
    local dir = self.plugin.downloader and self.plugin.downloader:defaultDir()
    if type(dir) == "string" and dir ~= "" then walk(dir, 1) end
    local ok_hist, history = pcall(require, "readhistory")
    if ok_hist and type(history) == "table" and type(history.hist) == "table" then
        for _, entry in ipairs(history.hist) do add(entry.file) end
    end
    return files
end

-- The Storyteller details of a downloaded book, if it belongs to this server
-- and account and the file is still the one downloaded (by size: hashing
-- every book would stall the reader).
function Library:storytellerBook(filepath)
    if self.deps.storytellerBook then return self.deps.storytellerBook(filepath) end
    local Sidecar = require("st_sidecar")
    local ok, data = pcall(function() return Sidecar:read(filepath) end)
    if not ok or type(data) ~= "table" then return nil end
    local config = self.plugin.config
    if type(data.book_uuid) ~= "string" or data.book_uuid == "" then return nil end
    if data.server_url ~= config:get("server_url") or data.user_id ~= config:get("user_id") then return nil end
    if type(data.format) ~= "string" then return nil end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    local size = ok_lfs and lfs.attributes(filepath, "size")
    if tonumber(data.local_file_size) and size and tonumber(data.local_file_size) ~= size then return nil end
    return { uuid = data.book_uuid, format = data.format }
end

function Library:openSettings(filepath)
    if self.deps.openSettings then return self.deps.openSettings(filepath) end
    local DocSettings = require("docsettings")
    return DocSettings:open(filepath)
end

-- A KOReader item for a server annotation, from the position the server
-- worked out for this copy of the book, or nil.
function Library.place(remote, format)
    local locations = type(remote.locations) == "table" and remote.locations[format]
    local start_xp = type(locations) == "table" and Model.crengineFrom(locations.start)
    local end_xp = type(locations) == "table" and Model.crengineFrom(locations["end"])
    if not start_xp and remote.format == format and type(remote.references) == "table" then
        start_xp = Model.crengineFrom(remote.references.start)
        end_xp = Model.crengineFrom(remote.references["end"])
    end
    if not start_xp then return nil end
    if remote.kind == "bookmark" then return { page = start_xp } end
    if not end_xp then return nil end
    return { page = start_xp, pos0 = start_xp, pos1 = end_xp }
end

local function byKey(list)
    local items = {}
    for _, item in ipairs(list) do
        if Model.isSyncable(item) then items[Model.itemKey(item)] = item end
    end
    return items
end

local function find(list, key)
    for i, item in ipairs(list) do
        if Model.isSyncable(item) and Model.itemKey(item) == key then return i, item end
    end
end

-- Applies a pull plan to a closed book's list. Returns the counts.
function Library.apply(state, list, plan, format)
    local done = { added = 0, removed = 0, updated = 0, unplaced = 0 }
    for _, step in ipairs(plan) do
        if step.op == "remove" then
            local index = find(list, step.key)
            if index then
                table.remove(list, index)
                done.removed = done.removed + 1
            end
            state.entries[step.uuid] = nil
        elseif step.op == "update" then
            local _, item = find(list, step.key)
            if item then
                for name, value in pairs(step.fields) do item[name] = value or nil end
                item.datetime_updated = os.date("%Y-%m-%d %H:%M:%S")
                state.entries[step.uuid].sig = Model.signature(item)
                done.updated = done.updated + 1
            end
        elseif step.op == "add" then
            local remote = step.remote
            local item = Library.place(remote, format)
            if item then
                for name, value in pairs(Model.localFields(remote)) do item[name] = value end
                item.datetime = Model.isoToLocal(remote.created) or os.date("%Y-%m-%d %H:%M:%S")
                if remote.modified and remote.modified ~= remote.created then
                    item.datetime_updated = Model.isoToLocal(remote.modified)
                end
                list[#list + 1] = item
                state.entries[remote.uuid] = {
                    key = Model.itemKey(item),
                    kind = remote.kind,
                    created = remote.created,
                    modified = remote.modified or remote.created,
                    sig = Model.signature(item),
                    synced = true,
                }
                done.added = done.added + 1
            else
                done.unplaced = done.unplaced + 1
            end
        end
    end
    return done
end

-- Pulls one closed book's changes into its settings. Returns the counts, or
-- nil and a reason when the book was left alone.
function Library:syncBook(filepath, book)
    local settings = self:openSettings(filepath)
    if not settings then return nil, "no_settings" end
    local list = settings:readSetting("annotations")
    if list == nil then
        -- Highlights still in KOReader's older format are converted when the
        -- book opens; writing a new list now would hide them.
        if settings:readSetting("highlight") or settings:readSetting("bookmarks") then
            return nil, "old_format"
        end
        list = {}
    end
    if type(list) ~= "table" then return nil, "old_format" end
    -- PDF-style (page number) annotations can't take crengine positions.
    if #list > 0 and type(list[1].page) ~= "string" then return nil, "not_epub" end

    local config = self.plugin.config
    local state = Model.loadState(settings:readSetting(SETTING), book.uuid, config:get("server_url"),
        config:get("user_id"))
    -- Notice local edits first, so a remote change never overwrites one the
    -- server hasn't seen.
    Model.refresh(state, list, Model.nowIso())

    local api = self.plugin.api
    local total = { added = 0, removed = 0, updated = 0, unplaced = 0 }
    local cursor = state.cursor
    for _ = 1, MAX_PULL_PAGES do
        local result = api:getAnnotationChanges(book.uuid, cursor, PULL_LIMIT)
        if not result.ok or type(result.data) ~= "table" then
            self.plugin.log:warn("library_annotation_pull_failed", { kind = result.kind, status = result.status })
            return nil, result.kind == "not_authenticated" and "auth" or "pull_failed"
        end
        local plan = Model.planPull(state, byKey(list), result.data.annotations)
        local done = Library.apply(state, list, plan, book.format)
        for name, value in pairs(done) do total[name] = total[name] + value end
        if result.data.cursor ~= nil then cursor = tostring(result.data.cursor) end
        if not result.data.more then break end
    end
    -- An item that couldn't be placed comes back when the book is opened,
    -- where the normal sync can also place a bookmark by its progression.
    if total.unplaced == 0 then state.cursor = cursor end

    local changed = total.added + total.removed + total.updated > 0
    if changed then
        settings:saveSetting("annotations", list)
        settings:saveSetting("annotations_externally_modified", true)
    end
    settings:saveSetting(SETTING, state)
    settings:flush()
    return total
end

-- Runs inside an Async task (HTTP in a child process). Skips the open book.
function Library:run()
    local summary = { books = 0, added = 0, removed = 0, updated = 0, unplaced = 0, skipped = 0, failed = 0 }
    local supported = self.plugin.annotations:serverSupports()
    if supported ~= true then
        summary.kind = supported == false and "unsupported" or "offline"
        return summary
    end
    local open = self.plugin.sync and self.plugin.sync:documentFile()
    for _, filepath in ipairs(self:bookFiles()) do
        if filepath ~= open then
            local book = self:storytellerBook(filepath)
            if book then
                local done, reason = self:syncBook(filepath, book)
                if done then
                    summary.books = summary.books + 1
                    for name in pairs({ added = 1, removed = 1, updated = 1, unplaced = 1 }) do
                        summary[name] = summary[name] + done[name]
                    end
                elseif reason == "auth" then
                    summary.kind = "auth"
                    return summary
                elseif reason == "pull_failed" then
                    summary.failed = summary.failed + 1
                else
                    summary.skipped = summary.skipped + 1
                end
            end
        end
    end
    summary.kind = "ok"
    return summary
end

function Library.message(summary)
    if not summary then return "Failed to sync highlights." end
    if summary.kind == "unsupported" then return "This Storyteller server doesn't sync highlights yet." end
    if summary.kind == "auth" then return "Storyteller authentication failed. Please relink device." end
    if summary.kind ~= "ok" then return "Failed to sync highlights." end
    local received = summary.added + summary.updated + summary.removed
    local text = string.format("Highlights synced for %d books. Received %d.", summary.books, received)
    if summary.unplaced > 0 then
        text = text .. string.format(" %d will be placed when you open their book.", summary.unplaced)
    end
    if summary.skipped > 0 then
        text = text .. string.format(" %d books will sync when you open them.", summary.skipped)
    end
    if summary.failed > 0 then
        text = text .. string.format(" %d books couldn't be reached; try again later.", summary.failed)
    end
    return text
end

-- The menu entry: syncs every downloaded book in the background, then shows
-- what came in. The open book also gets its normal sync.
function Library:syncAll()
    local InfoMessage = require("ui/widget/infomessage")
    local UIManager = require("ui/uimanager")
    if not self.plugin.config:isLoggedIn() then
        UIManager:show(InfoMessage:new{ text = "Link this device to Storyteller first." })
        return
    end
    UIManager:show(InfoMessage:new{ text = "Syncing highlights for all books…", timeout = 2 })
    local summary
    self.plugin.api:whenConnected(function() summary = self:run() end, {
        owner = self,
        key = "library_annotations",
        guard = function() return not (self.plugin.sync and self.plugin.sync.suspended) end,
        finished = function()
            UIManager:show(InfoMessage:new{ text = Library.message(summary) })
            if self.plugin.isDocumentOpen and self.plugin:isDocumentOpen() then
                self.plugin.annotations:sync(false)
            end
        end,
    })
end

return Library
