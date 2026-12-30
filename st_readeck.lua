-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Installs and updates the Readeck plugin, a separate KOReader plugin that
-- brings saved web articles to the device.
--
-- Its repository has no releases, so the newest commit of its main branch that
-- changed the plugin's folder is what gets installed. GitHub packs the whole
-- repository; only the plugin's folder is unpacked, next to this plugin's
-- folder, checked, then swapped in. An older copy is kept as
-- "readeck.koplugin.bak". Readeck keeps its settings and sign-in in KOReader's
-- settings folder and the articles elsewhere, so none of them are touched.
-- st_readeck_setup.lua fills those settings in, when the user asks for it.

local lfs = require("libs/libkoreader-lfs")
local Update = require("st_update")

local Readeck = {
    REPO = "andre5542/readeck-koplugin",
    BRANCH = "main",
    FOLDER = "readeck.koplugin",
    -- Written into the installed copy, so that a copy put there by hand
    -- afterwards is not taken for this one.
    MARKER = ".installed-commit",
    STAGING = ".readeck-install",
    -- Set after an install, until KOReader restarts.
    restart_needed = false,
}

local function readFile(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

-- The folder that holds this plugin, and so the one to install into.
function Readeck:pluginsDir()
    local dir = Update.pluginDir()
    return dir and dir:match("^(.*)/[^/]+$")
end

-- nil when Readeck is not installed, otherwise its version and, when this
-- plugin installed it, the commit it came from.
function Readeck:installed()
    local parent = self:pluginsDir()
    if not parent then return nil end
    local dir = parent .. "/" .. self.FOLDER
    if not lfs.attributes(dir .. "/main.lua", "mode") then return nil end
    local version = (readFile(dir .. "/readeck/version.lua") or ""):match('return%s+"([^"]+)"')
    local commit = (readFile(dir .. "/" .. self.MARKER) or ""):match("^(%x+)")
    return { version = version or "?", commit = commit }
end

function Readeck:menuText()
    if self.restart_needed then return "Readeck plugin (restart KOReader to use it)" end
    local installed = self:installed()
    if not installed then return "Install the Readeck plugin" end
    return string.format("Readeck plugin updates (version %s)", installed.version)
end

-- Runs in a child process: returns plain data only.
function Readeck:fetchLatest(config)
    local base = Update:apiBase(config)
    local result = Update.fetchJson(string.format("%s/repos/%s/commits?sha=%s&path=%s&per_page=1",
        base, self.REPO, self.BRANCH, self.FOLDER))
    if not result.ok then return result end
    local newest = result.data[1]
    local commit = type(newest) == "table" and newest.sha
    if type(commit) ~= "string" or not commit:match("^%x+$") or #commit < 40 then
        return { ok = false, kind = "bad_response" }
    end
    local details = type(newest.commit) == "table" and newest.commit or {}
    local committer = type(details.committer) == "table" and details.committer or {}
    return {
        ok = true,
        commit = commit,
        date = tostring(committer.date or ""):match("^%d%d%d%d%-%d%d%-%d%d"),
        zip_url = string.format("%s/repos/%s/zipball/%s", base, self.REPO, commit),
    }
end

local function findFolder(staging, folder)
    for entry in lfs.dir(staging) do
        local path = staging .. "/" .. entry .. "/" .. folder
        if entry ~= "." and entry ~= ".." and lfs.attributes(path, "mode") == "directory" then
            return path
        end
    end
end

-- Every Lua file must at least be readable as Lua. Nothing is run.
local function checkLua(dir)
    for entry in lfs.dir(dir) do
        local path = dir .. "/" .. entry
        if entry ~= "." and entry ~= ".." then
            if lfs.attributes(path, "mode") == "directory" then
                local ok, err = checkLua(path)
                if not ok then return false, err end
            elseif entry:match("%.lua$") then
                local chunk, err = loadfile(path)
                if not chunk then return false, tostring(err) end
            end
        end
    end
    return true
end

-- Downloads, unpacks and checks the plugin, without touching an installed
-- copy. Runs in a child process: returns plain data only.
function Readeck:prepare(latest, zip_path)
    local parent = self:pluginsDir()
    if not parent then return { ok = false, kind = "install_error", detail = "plugin folder not found" } end
    -- GitHub ends a repository zip with the commit it was made from, so a
    -- download that was cut off, or is of something else, doesn't match.
    local result = Update:download(latest.zip_url, zip_path, nil, latest.commit)
    if not result.ok then return result end
    local staging = parent .. "/" .. self.STAGING
    Update.removeTree(staging)
    lfs.mkdir(staging)
    local ok, err = Update.extract(zip_path, staging, self.FOLDER)
    os.remove(zip_path)
    local fresh = ok and findFolder(staging, self.FOLDER)
    if ok and not (fresh and lfs.attributes(fresh .. "/main.lua", "mode")
            and lfs.attributes(fresh .. "/_meta.lua", "mode")) then
        ok, err = false, "zip does not hold " .. self.FOLDER
    end
    if ok then ok, err = checkLua(fresh) end
    if ok then
        local marker = io.open(fresh .. "/" .. self.MARKER, "w")
        ok = marker and marker:write(latest.commit, "\n") and true or false
        if marker then ok = marker:close() and ok end
        err = "could not write to the plugins folder"
    end
    if not ok then
        Update.removeTree(staging)
        return { ok = false, kind = "damaged", detail = tostring(err) }
    end
    return { ok = true, fresh = fresh }
end

-- Moves the prepared copy in. Returns true, or false and a reason.
function Readeck:finish(fresh)
    local parent = self:pluginsDir()
    local ok, err = Update.swapIn(fresh, parent .. "/" .. self.FOLDER)
    Update.removeTree(parent .. "/" .. self.STAGING)
    if ok then self.restart_needed = true end
    return ok, err
end

function Readeck:cleanUp(zip_path)
    os.remove(zip_path)
    local parent = self:pluginsDir()
    if parent then Update.removeTree(parent .. "/" .. self.STAGING) end
end

-- Texts ----------------------------------------------------------------------

local ERRORS = {
    network_error = "Could not reach GitHub, or the connection was lost. Check that Wi-Fi is on and has Internet access.",
    timeout = "GitHub took too long to answer. Try again later.",
    incomplete = "The download was cut off. Try again.",
    not_a_zip = "The download was not the plugin. Try again later.",
    damaged = "The download was damaged or could not be unpacked. Check the free space on this device, then try again.",
    storage_error = "The download could not be saved. Check the free space on this device.",
}

function Readeck.errorText(result)
    result = result or {}
    local text = ERRORS[result.kind] or "The Readeck plugin could not be downloaded from GitHub."
    if result.kind == "http_error" then
        -- 403 and 429: too many requests from this network in the last hour.
        text = (result.status == 403 or result.status == 429)
            and "GitHub is refusing requests from this network for now. Try again in an hour."
            or string.format("GitHub answered with an error (HTTP %s). Try again later.", tostring(result.status))
    end
    return text .. "\n\nNothing was changed."
end

-- What to ask before downloading, or nil when there is nothing to install.
function Readeck.question(installed, latest)
    local from = latest.date and ("The newest one is from " .. latest.date .. ".") or ""
    if not installed then
        return "Install the Readeck plugin?\n\nIt brings the web articles you saved on your Readeck server to this device. "
            .. from, "Install"
    end
    if installed.commit == latest.commit then return nil end
    local keeps = "\n\nYour Readeck settings, sign-in and articles stay."
    if not installed.commit then
        return "The Readeck plugin on this device was copied by hand, so its age is unknown. Replace it with the newest? "
            .. from .. keeps, "Replace"
    end
    return "A newer Readeck plugin is available. Update now? " .. from .. keeps, "Update"
end

Readeck.SETUP_QUESTION = "The Readeck plugin is installed. Set it up now?\n\n"
    .. "It needs your server's address and your sign-in. The address is filled in from Storyteller's."

-- keeps_settings: an update, or an install over settings that were there.
function Readeck.doneText(keeps_settings)
    if keeps_settings then
        return "The Readeck plugin is ready. Restart KOReader now to start using it?"
    end
    return "The Readeck plugin is installed. Restart KOReader now to start using it?\n\n"
        .. "To set it up later, choose Storyteller > Set up Readeck. Set it up there rather than in its own menu, "
        .. "where a sync removes the articles you finished unless you turn that off."
end

-- Screen ---------------------------------------------------------------------

function Readeck.askRestart(text)
    local ConfirmBox = require("ui/widget/confirmbox")
    local UIManager = require("ui/uimanager")
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = "Restart",
        cancel_text = "Later",
        ok_callback = function() UIManager:restartKOReader() end,
    })
end

-- After a setup that was put off or cancelled, a new copy still needs one.
function Readeck.offerRestart()
    if not Readeck.restart_needed then return end
    Readeck.askRestart(Readeck.doneText(require("st_readeck_setup").current().configured))
end

function Readeck.show(text)
    local InfoMessage = require("ui/widget/infomessage")
    require("ui/uimanager"):show(InfoMessage:new{ text = text })
end

function Readeck.busy(Async, text)
    local InfoMessage = require("ui/widget/infomessage")
    local message = InfoMessage:new{ text = text }
    require("ui/uimanager"):show(message)
    return Async:trackWidget(message)
end

-- The entry's text changes with an install, so an open menu is redrawn.
local function refreshMenu(menu)
    if menu and menu.updateItems and require("ui/uimanager"):isWidgetShown(menu.show_parent) then
        menu:updateItems()
    end
end

-- plugin is the Storyteller plugin instance, menu the open menu, if any.
function Readeck.open(plugin, menu)
    if Readeck.restart_needed then
        Readeck.askRestart("The Readeck plugin is ready. Restart KOReader now to start using it?")
        return
    end
    local Async = require("st_async")
    local NetworkMgr = require("ui/network/manager")
    -- Being connected is enough to try: without Internet access the check
    -- fails with a message instead of doing nothing.
    NetworkMgr:runWhenConnected(function()
        Async:run(plugin, "readeck_check", nil, function()
            local close = Readeck.busy(Async, "Checking for the Readeck plugin…")
            local latest = Async:await(function() return Readeck:fetchLatest(plugin.config) end, 60)
            close()
            if not latest or not latest.ok then
                Readeck.show(Readeck.errorText(latest))
                return
            end
            local installed = Readeck:installed()
            local text, action = Readeck.question(installed, latest)
            if not text then
                Readeck.show(string.format("The Readeck plugin is up to date (version %s).", installed.version))
                return
            end
            local ConfirmBox = require("ui/widget/confirmbox")
            require("ui/uimanager"):show(ConfirmBox:new{
                text = text,
                ok_text = action,
                ok_callback = function() Readeck.install(plugin, latest, menu) end,
            })
        end)
    end)
end

function Readeck.install(plugin, latest, menu)
    local Async = require("st_async")
    local DataStorage = require("datastorage")
    Async:run(plugin, "readeck_install", nil, function()
        local close = Readeck.busy(Async, "Downloading the Readeck plugin…")
        local zip_path = DataStorage:getDataDir() .. "/readeck-install.zip"
        local was_installed = Readeck:installed() ~= nil
        local result = Async:await(function() return Readeck:prepare(latest, zip_path) end, 300)
        close()
        if not result or not result.ok then
            Readeck:cleanUp(zip_path)
            plugin.log:warn("readeck_install_failed", { reason = tostring(result and (result.detail or result.kind)) })
            Readeck.show(Readeck.errorText(result))
            return
        end
        local ok, err = Readeck:finish(result.fresh)
        if not ok then
            plugin.log:warn("readeck_install_failed", { reason = tostring(err) })
            Readeck.show("The Readeck plugin could not be installed: " .. tostring(err) .. ".\n\nNothing was changed.")
            return
        end
        plugin.log:info("readeck_installed", { version = latest.commit })
        refreshMenu(menu)
        -- Settings can be there without the plugin, from an earlier copy.
        local Setup = require("st_readeck_setup")
        if was_installed or Setup.current().configured then
            Readeck.askRestart(Readeck.doneText(true))
            return
        end
        local ConfirmBox = require("ui/widget/confirmbox")
        require("ui/uimanager"):show(ConfirmBox:new{
            text = Readeck.SETUP_QUESTION,
            ok_text = "Set up",
            cancel_text = "Later",
            ok_callback = function() Setup.open(plugin) end,
            cancel_callback = Readeck.offerRestart,
        })
    end)
end

return Readeck
