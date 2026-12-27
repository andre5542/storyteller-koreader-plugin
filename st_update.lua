-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Updates the plugin from the latest GitHub release of its repository.
--
-- The release must carry a zip asset whose root is a single
-- "storyteller.koplugin" folder (the release workflow builds it). The new copy
-- is unpacked next to the running one, checked, then swapped in; the old copy
-- is kept as "storyteller.koplugin.bak" so it can be restored by hand.

local http = require("socket.http")
local https = require("ssl.https")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socketutil = require("socketutil")

local Update = {
    -- Fill in once the plugin's own repository exists, as "owner/name".
    -- A value saved in the settings ("update_repo") takes precedence.
    REPO = "andre5542/storyteller-koreader-plugin",
    API_BASE = "https://api.github.com",
    CHECK_INTERVAL = 24 * 60 * 60,
    FOLDER = "storyteller.koplugin",
}

local function pluginDir()
    local source = debug.getinfo(1, "S").source or ""
    local dir = source:match("^@(.*)/[^/]*$")
    return dir
end
Update.pluginDir = pluginDir

local function trim(s)
    return type(s) == "string" and s:match("^%s*(.-)%s*$") or ""
end

function Update:repo(config)
    local repo = trim(config and config:get("update_repo") or "")
    if repo == "" then repo = trim(self.REPO) end
    if not repo:match("^[%w%-%._]+/[%w%-%._]+$") then return nil end
    return repo
end

function Update:apiBase(config)
    local base = trim(config and config:get("update_api_base") or "")
    if base == "" then base = self.API_BASE end
    return (base:gsub("/+$", ""))
end

function Update:currentVersion()
    local ok, meta = pcall(dofile, (pluginDir() or ".") .. "/_meta.lua")
    return ok and type(meta) == "table" and meta.version or "0"
end

-- "v1.2.10-xpointer-fix" -> {1, 2, 10}
local function versionParts(version)
    local parts = {}
    local core = trim(tostring(version or "")):gsub("^[vV]", ""):match("^[%d%.]+") or ""
    for n in core:gmatch("%d+") do table.insert(parts, tonumber(n)) end
    return parts
end

function Update.isNewer(remote, current)
    local a, b = versionParts(remote), versionParts(current)
    if #a == 0 then return false end
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

local function transportFor(url)
    return url:match("^https://") and https or http
end

-- GET with redirects followed by hand: release assets redirect to another
-- host, and LuaSocket does not follow a redirect from one host to another.
-- The body is kept in memory; the plugin zip is well under a megabyte.
local function get(url, accept)
    for _ = 1, 5 do
        local body = {}
        local ok, completed, code, headers = pcall(function()
            return transportFor(url).request{
                url = url,
                method = "GET",
                headers = {
                    ["Accept"] = accept or "application/vnd.github+json",
                    ["User-Agent"] = "storyteller.koplugin",
                },
                redirect = false,
                sink = ltn12.sink.table(body),
            }
        end)
        if not ok or not completed then
            return { ok = false, kind = "network_error", detail = tostring(completed or code) }
        end
        if code == 301 or code == 302 or code == 303 or code == 307 or code == 308 then
            local location = headers and (headers.location or headers.Location)
            if not location then return { ok = false, kind = "bad_redirect", status = code } end
            url = location
        elseif code ~= 200 then
            return { ok = false, kind = "http_error", status = code }
        else
            return { ok = true, body = table.concat(body) }
        end
    end
    return { ok = false, kind = "too_many_redirects" }
end

local function pickAsset(release)
    local fallback
    for _, asset in ipairs(type(release.assets) == "table" and release.assets or {}) do
        local name = tostring(asset.name or "")
        if name:match("%.zip$") and asset.browser_download_url then
            if name:find("koplugin", 1, true) then return asset end
            fallback = fallback or asset
        end
    end
    return fallback
end

-- Runs in a child process: returns plain data only.
function Update:fetchLatest(config)
    local repo = self:repo(config)
    if not repo then return { ok = false, kind = "no_repo" } end
    local result = Update.fetchJson(string.format("%s/repos/%s/releases/latest", self:apiBase(config), repo))
    if not result.ok then
        -- GitHub answers 404 here when the repository has no published release yet.
        if result.kind == "http_error" and result.status == 404 then
            return { ok = false, kind = "no_release" }
        end
        return result
    end
    local release = result.data
    local asset = pickAsset(release)
    if not asset then return { ok = false, kind = "no_asset", tag = release.tag_name } end
    return {
        ok = true,
        tag = tostring(release.tag_name or ""),
        name = tostring(release.name or release.tag_name or ""),
        notes = tostring(release.body or ""),
        asset_url = asset.browser_download_url,
        asset_size = tonumber(asset.size),
    }
end

-- Runs in a child process. Reads a JSON answer from GitHub.
function Update.fetchJson(url)
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local result = get(url)
    socketutil:reset_timeout()
    if not result.ok then return result end
    local ok, data = pcall(rapidjson.decode, result.body)
    if not ok or type(data) ~= "table" then return { ok = false, kind = "bad_response" } end
    return { ok = true, data = data }
end

-- Runs in a child process. expected_size and expected_end are optional: the
-- length of the file, and the text its last bytes must be.
function Update:download(asset_url, filepath, expected_size, expected_end)
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local result = get(asset_url, not expected_end and "application/octet-stream" or nil)
    socketutil:reset_timeout()
    if not result.ok then return result end
    if expected_size and #result.body ~= expected_size then
        return { ok = false, kind = "size_mismatch", bytes = #result.body }
    end
    if result.body:sub(1, 2) ~= "PK" then return { ok = false, kind = "not_a_zip" } end
    if expected_end and result.body:sub(-#expected_end) ~= expected_end then
        return { ok = false, kind = "incomplete", bytes = #result.body }
    end
    local file, err = io.open(filepath, "wb")
    if not file then return { ok = false, kind = "storage_error", detail = err } end
    local written = file:write(result.body)
    local closed = file:close()
    if not written or not closed then
        os.remove(filepath)
        return { ok = false, kind = "storage_error" }
    end
    return { ok = true, bytes = #result.body }
end

local function removeTree(path)
    -- A link is removed itself, never what it points to.
    local mode = lfs.symlinkattributes(path, "mode")
    if not mode then return true end
    if mode == "directory" then
        for entry in lfs.dir(path) do
            if entry ~= "." and entry ~= ".." then removeTree(path .. "/" .. entry) end
        end
        return lfs.rmdir(path)
    end
    return os.remove(path)
end
Update.removeTree = removeTree

local function mkdirs(path)
    -- KOReader starts plugins from a relative path on the Kindle.
    local current = path:sub(1, 1) == "/" and "" or "."
    for part in path:gmatch("[^/]+") do
        current = current .. "/" .. part
        if not lfs.attributes(current, "mode") then lfs.mkdir(current) end
    end
end

-- folder is optional: unpacks only what is inside a folder of that name, one
-- level below the zip's top folder (how GitHub packs a repository).
local function extract(zip_path, dest, folder)
    local has_archiver, Archiver = pcall(require, "ffi/archiver")
    if has_archiver and Archiver and Archiver.Reader then
        local arc = Archiver.Reader:new()
        if not arc:open(zip_path) then return false, tostring(arc.err) end
        for entry in arc:iterate() do
            local path = tostring(entry.path or "")
            if path:find("%.%.") or path:sub(1, 1) == "/" then
                arc:close()
                return false, "unsafe path in zip"
            end
            local inside = path:match("^[^/]+/([^/]+)/")
            if entry.mode == "file" and (not folder or inside == folder) then
                mkdirs(dest .. "/" .. (path:match("^(.*)/[^/]*$") or ""))
                if not arc:extractToPath(entry.path, dest .. "/" .. path) then
                    local reason = tostring(arc.err) -- closing clears it
                    arc:close()
                    return false, reason
                end
            end
        end
        local err = arc.err
        arc:close()
        return err == nil, err
    end
    -- Older KOReader builds have no archiver; Kindle and Kobo ship unzip.
    local only = folder and string.format(" '*/%s/*'", folder) or ""
    local rc = os.execute(string.format("unzip -qo %q%s -d %q", zip_path, only, dest))
    return rc == 0 or rc == true, "unzip failed"
end
Update.extract = extract

-- Puts the folder fresh in the place of dir and keeps the old copy, if there
-- is one, as dir.bak. Returns true, or false and a reason with dir unchanged.
function Update.swapIn(fresh, dir)
    local backup = dir .. ".bak"
    local replaces = lfs.symlinkattributes(dir, "mode") ~= nil
    if replaces then
        removeTree(backup)
        if not os.rename(dir, backup) then
            return false, "could not move the current copy aside"
        end
    end
    if not os.rename(fresh, dir) then
        if replaces then os.rename(backup, dir) end
        return false, "could not move the new copy in"
    end
    return true
end

-- Unpacks the zip and swaps it in. Returns true, or false and a reason.
function Update:install(zip_path)
    local dir = pluginDir()
    if not dir then return false, "plugin folder not found" end
    local parent = dir:match("^(.*)/[^/]+$")
    local staging = parent .. "/.storyteller-update"
    removeTree(staging)
    lfs.mkdir(staging)
    local ok, err = extract(zip_path, staging)
    os.remove(zip_path)
    local fresh = staging .. "/" .. self.FOLDER
    if not ok or not lfs.attributes(fresh .. "/_meta.lua", "mode")
            or not lfs.attributes(fresh .. "/main.lua", "mode") then
        removeTree(staging)
        return false, ok and "zip does not hold " .. self.FOLDER or err
    end
    local swapped, reason = Update.swapIn(fresh, dir)
    removeTree(staging)
    return swapped, reason
end

function Update:shouldAutoCheck(config, now)
    if not config:get("update_auto", false) or not self:repo(config) then return false end
    local last = tonumber(config:get("update_last_check", 0)) or 0
    return (now or os.time()) - last >= self.CHECK_INTERVAL
end

return Update
