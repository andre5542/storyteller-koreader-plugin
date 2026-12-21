-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Cover thumbnails for the library view, cached on the device so a page of
-- covers shows at once, without Wi-Fi, after the first time it is seen.

local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local sha2 = require("ffi/sha2")

local Models = require("st_models")

local Covers = {}

-- Asked of the server once per book; big enough for a 3x3 grid on a 300 dpi
-- Kindle, small enough to stay around 30-60 KB as a JPEG.
Covers.REQUEST_SIZE = 600

function Covers:new(plugin)
    local obj = {
        plugin = plugin,
        dir = DataStorage:getDataDir() .. "/cache/storyteller-covers",
    }
    setmetatable(obj, { __index = self })
    return obj
end

function Covers:ensureDir()
    if lfs.attributes(self.dir, "mode") == "directory" then
        return true
    end
    lfs.mkdir(DataStorage:getDataDir() .. "/cache")
    return lfs.mkdir(self.dir) == true or lfs.attributes(self.dir, "mode") == "directory"
end

-- The image's own hash when the server sends it, so a changed cover is fetched
-- again; otherwise the book and its last change.
function Covers:key(entry)
    if entry.cover_sha then
        return entry.cover_sha
    end
    local book = entry.book or {}
    local stamp = tostring(book.updatedAt or "")
    for _, relation in ipairs({ book.ebook, book.readaloud }) do
        if type(relation) == "table" then
            stamp = stamp .. "|" .. tostring(relation.updatedAt or "")
        end
    end
    return sha2.md5(tostring(entry.uuid) .. "|" .. stamp)
end

function Covers:path(entry)
    return self.dir .. "/" .. self:key(entry) .. ".jpg"
end

function Covers:missingMarker(entry)
    return self.dir .. "/" .. self:key(entry) .. ".none"
end

-- Path of the cached image, or nil. Memoized on the entry for one view.
function Covers:cached(entry)
    if entry._cover_path ~= nil then
        return entry._cover_path or nil
    end
    local path = self:path(entry)
    if lfs.attributes(path, "mode") == "file" then
        entry._cover_path = path
        return path
    end
    return nil
end

function Covers:needsFetch(entry)
    if self:cached(entry) then
        return false
    end
    return lfs.attributes(self:missingMarker(entry), "mode") ~= "file"
end

-- Fetches every missing cover in entries, in one background job.
-- on_done(fetched_count) runs on the UI side when it finishes.
function Covers:fetch(entries, owner, guard, on_done)
    local wanted = {}
    for _, entry in ipairs(entries) do
        if not entry.heading and entry.uuid and self:needsFetch(entry) then
            table.insert(wanted, {
                path = "/api/v2/books/" .. Models.urlEncode(entry.uuid) .. "/cover?h="
                    .. Covers.REQUEST_SIZE .. "&format=jpeg",
                filepath = self:path(entry),
                marker = self:missingMarker(entry),
            })
        end
    end
    if #wanted == 0 or not self:ensureDir() then
        return false
    end
    local http = self.plugin.http
    local result
    return self.plugin.api:run(function()
        -- One child process fetches the whole page of covers.
        result = require("st_async"):await(function()
            local fetched, missing = 0, 0
            for _, item in ipairs(wanted) do
                local response = http:fetchImage{ path = item.path, filepath = item.filepath }
                if response.ok then
                    fetched = fetched + 1
                elseif response.kind == "no_image" then
                    local file = io.open(item.marker, "wb")
                    if file then file:close() end
                    missing = missing + 1
                elseif response.kind == "not_authenticated" or response.kind == "network_error"
                        or response.kind == "timeout" then
                    break
                end
            end
            return { ok = true, fetched = fetched, missing = missing }
        end, 30 * #wanted + 15)
    end, {
        owner = owner,
        key = "covers",
        guard = guard,
        finished = function(ok)
            if on_done then
                on_done(ok and type(result) == "table" and result.fetched or 0)
            end
        end,
    })
end

function Covers:clear()
    if lfs.attributes(self.dir, "mode") ~= "directory" then
        return 0
    end
    local removed = 0
    for name in lfs.dir(self.dir) do
        if name ~= "." and name ~= ".." then
            if os.remove(self.dir .. "/" .. name) then
                removed = removed + 1
            end
        end
    end
    return removed
end

return Covers
