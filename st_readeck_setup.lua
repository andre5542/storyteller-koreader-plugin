-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Sets up the Readeck plugin: its server address, its sign-in, its folder and
-- the two settings that decide what a sync does to finished articles.
--
-- Readeck usually runs on the same machine as Storyteller, so the address
-- starts as Storyteller's host with Readeck's port. Everything is shown and can
-- be changed before anything is saved.
--
-- Readeck's API takes tokens only, and hands them out through the OAuth device
-- flow: an app asks for a code and somebody signed in to Readeck approves it.
-- signIn() does the approving too: it signs in on Readeck's own login page with
-- the typed name and password, approves its own code and forgets the session.
-- The password goes to that address and nowhere else, and is neither saved nor
-- logged. When Readeck wants more than a password (two-step sign-in), the code
-- is left for the owner to approve on another device.
--
-- The result is written where the Readeck plugin keeps it, in the "readeck"
-- table of settings/readeck.lua, under its own names.

local http = require("socket.http")
local https = require("ssl.https")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socketutil = require("socketutil")

local Setup = {
    PORT = 8000,
    FOLDER = "Readeck",
}

local GRANT = "urn:ietf:params:oauth:grant-type:device_code"
-- What the Readeck plugin itself asks for.
local SCOPES = "bookmarks:read bookmarks:write"
-- Login pages are HTML of which only the status counts, so the rest is dropped.
local MAX_ANSWER_BYTES = 64 * 1024
local BLOCK_TIMEOUT, TOTAL_TIMEOUT = 10, 20

local function filled(value)
    return type(value) == "string" and value ~= ""
end

-- Address --------------------------------------------------------------------

-- Storyteller's host with Readeck's port, whatever port, path or scheme
-- Storyteller has. nil when there is no Storyteller address.
function Setup.addressBeside(storyteller_url)
    local host = type(storyteller_url) == "string" and storyteller_url:match("^https?://([^/?#]+)")
    if not host then return nil end
    host = host:gsub("^.*@", "")
    host = host:match("^%[.-%]") or host:gsub(":%d*$", "")
    if host == "" then return nil end
    return string.format("http://%s:%d", host, Setup.PORT)
end

-- A typed address as the requests need it, or nil when it is not one.
function Setup.cleanAddress(config, typed)
    local url = config:normalizeServerUrl(typed)
    if not filled(url) then return nil end
    return (url:gsub("/api$", ""):gsub("/+$", ""))
end

-- Readeck --------------------------------------------------------------------
-- These run in a child process: they take and return plain data only.

local function encode(fields)
    local parts = {}
    for _, field in ipairs(fields) do
        parts[#parts + 1] = field[1] .. "=" .. field[2]:gsub("[^%w%-_%.~]", function(char)
            return string.format("%%%02X", char:byte())
        end)
    end
    return table.concat(parts, "&")
end

-- Returns the status, the headers and the text, or nil when nothing answered.
-- A redirect is returned, never followed.
local function send(method, url, fields, cookie)
    local body = fields and encode(fields)
    local headers = { ["Accept"] = "application/json, */*", ["Accept-Encoding"] = "identity" }
    if body then
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        headers["Content-Length"] = tostring(#body)
    end
    headers["Cookie"] = cookie
    local chunks, size = {}, 0
    socketutil:set_timeout(BLOCK_TIMEOUT, TOTAL_TIMEOUT)
    local ok, completed, status, answer_headers = pcall(function()
        return (url:match("^https://") and https or http).request{
            method = method,
            url = url,
            headers = headers,
            redirect = false,
            source = body and ltn12.source.string(body),
            sink = function(chunk)
                if chunk and size < MAX_ANSWER_BYTES then
                    size = size + #chunk
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end,
        }
    end)
    socketutil:reset_timeout()
    if not ok or not completed or type(status) ~= "number" then return nil end
    return status, answer_headers or {}, table.concat(chunks)
end

local function decode(text)
    local ok, data = pcall(rapidjson.decode, text or "")
    return ok and type(data) == "table" and data or {}
end

-- Is there a Readeck at this address that can sign apps in?
function Setup.check(server)
    local status, _, text = send("GET", server .. "/api/info")
    if not status then return { result = "no_answer" } end
    local info = status == 200 and decode(text) or {}
    local signs_in = false
    for _, feature in ipairs(type(info.features) == "table" and info.features or {}) do
        signs_in = signs_in or feature == "oauth"
    end
    if not signs_in then return { result = "not_readeck" } end
    local version = type(info.version) == "table" and (info.version.canonical or info.version.release)
    return { result = "found", version = filled(version) and version or nil, info = info }
end

function Setup.requestCode(server)
    local found = Setup.check(server)
    if found.result ~= "found" then return found end
    local status, _, text = send("POST", server .. "/api/oauth/client", {
        { "client_name", "Readeck for KOReader" },
        { "client_uri", "https://github.com/andre5542/readeck-koplugin" },
        { "software_id", "storyteller-koreader-plugin" },
        { "software_version", "1" },
        { "grant_types", GRANT },
    })
    if not status then return { result = "no_answer" } end
    local client = decode(text)
    if status ~= 201 or not filled(client.client_id) then return { result = "unexpected", status = status } end
    status, _, text = send("POST", server .. "/api/oauth/device", {
        { "client_id", client.client_id }, { "scope", SCOPES },
    })
    if not status then return { result = "no_answer" } end
    local device = decode(text)
    if status ~= 200 or not (filled(device.device_code) and filled(device.user_code)
            and filled(device.verification_uri)) then
        return { result = "unexpected", status = status }
    end
    return {
        result = "waiting",
        info = found.info,
        code = {
            client_id = client.client_id,
            device_code = device.device_code,
            user_code = device.user_code,
            address = device.verification_uri,
            address_with_code = filled(device.verification_uri_complete) and device.verification_uri_complete or nil,
            interval = math.min(math.max(tonumber(device.interval) or 5, 1), 60),
            lifetime = math.min(math.max(tonumber(device.expires_in) or 300, 30), 3600),
        },
    }
end

-- Collects the token of an approved code.
function Setup.collect(server, code)
    local status, _, text = send("POST", server .. "/api/oauth/token", {
        { "grant_type", GRANT }, { "client_id", code.client_id }, { "device_code", code.device_code },
    })
    -- A lost answer is not a refusal: Readeck hands out the same token again.
    if not status or status >= 500 then return { result = "waiting" } end
    local answer = decode(text)
    if status >= 200 and status < 300 and filled(answer.access_token) then
        return {
            result = "signed_in",
            token = answer.access_token,
            refresh_token = filled(answer.refresh_token) and answer.refresh_token or nil,
            expires_in = tonumber(answer.expires_in),
            client_id = code.client_id,
        }
    end
    local reasons = {
        authorization_pending = "waiting",
        slow_down = "waiting",
        access_denied = "declined",
        expired_token = "expired",
    }
    return { result = reasons[answer.error] or "unexpected", status = status }
end

local function leadsToLogin(headers)
    return tostring(headers["location"] or ""):find("/login", 1, true) ~= nil
end

function Setup.signIn(server, username, password)
    local asked = Setup.requestCode(server)
    if asked.result ~= "waiting" then return asked end
    local function needsCode()
        return { result = "needs_code", code = asked.code, info = asked.info }
    end
    local status, headers = send("POST", server .. "/login",
        { { "username", username }, { "password", password } })
    if not status then return { result = "no_answer" } end
    if status == 401 or status == 403 or status == 422 then return { result = "refused" } end
    local cookie = tostring(headers["set-cookie"] or ""):match("^[^;]+")
    if status ~= 303 or not cookie or leadsToLogin(headers) then return needsCode() end
    status, headers = send("POST", server .. "/device",
        { { "user_code", asked.code.user_code }, { "granted", "true" } }, cookie)
    if status ~= 303 or leadsToLogin(headers) then return needsCode() end
    local collected = Setup.collect(server, asked.code)
    if collected.result == "waiting" then return needsCode() end
    collected.info = asked.info
    return collected
end

-- Settings -------------------------------------------------------------------

local function settingsFile()
    local LuaSettings = require("luasettings")
    return LuaSettings:open(require("datastorage"):getSettingsDir() .. "/readeck.lua")
end

-- The running Readeck plugin, once for the file browser and once for the book.
-- It saves all its settings from memory, so a change made only in the file
-- would be undone.
local function running()
    local list = {}
    for _, module in ipairs{ "apps/filemanager/filemanager", "apps/reader/readerui" } do
        local ui = package.loaded[module] and package.loaded[module].instance
        local readeck = ui and ui.readeck
        if readeck and readeck.saveSettings then list[#list + 1] = readeck end
    end
    return list
end

local KEYS = {
    "server_url", "access_token", "auth_token", "directory", "process_completion_on_sync", "sync_reading_progress",
}

function Setup.current()
    local source = running()[1] or settingsFile():readSetting("readeck", {})
    local current = {}
    for _, key in ipairs(KEYS) do current[key] = source[key] end
    current.configured = filled(current.server_url) or filled(current.access_token) or filled(current.auth_token)
    current.signed_in = filled(current.access_token) or filled(current.auth_token)
    return current
end

-- What the form changes, under the Readeck plugin's names. Only what the form
-- showed: other settings stay as they are.
function Setup.changes(form, signed_in, now)
    local changes = { server_url = form.server, directory = form.directory }
    if form.server ~= form.saved_server or signed_in then
        -- A token must never be offered to another server, and an API token
        -- would be used instead of this sign-in.
        changes.access_token = ""
        changes.auth_token = ""
        changes.cached_auth_token = ""
        changes.oauth_refresh_token = ""
        changes.token_expiry = 0
        changes.token_stored_at = 0
        -- false: the plugin asks the server again.
        changes.server_info = signed_in and signed_in.info or false
    end
    if signed_in then
        changes.access_token = signed_in.token
        changes.oauth_refresh_token = signed_in.refresh_token or ""
        changes.oauth_client_id = signed_in.client_id
        changes.token_stored_at = now
        changes.token_expiry = now + ((signed_in.expires_in or 0) > 0 and signed_in.expires_in or 365 * 24 * 60 * 60)
        changes.cached_auth_method = "oauth"
        changes.cached_server_url = form.server
    end
    if form.first_time then
        changes.process_completion_on_sync = not form.keep_finished
        changes.sync_reading_progress = form.sync_progress
        -- Without it, Readeck's first start takes the "off" above for an old
        -- version's default and turns it on again.
        changes.completion_action_sync_policy_version = 1
    end
    return changes
end

-- Returns true once the changes can be read back from the device.
function Setup.save(changes)
    if filled(changes.directory) and lfs.attributes(changes.directory, "mode") ~= "directory" then
        require("util").makePath(changes.directory)
        if lfs.attributes(changes.directory, "mode") ~= "directory" then return false, "folder" end
    end
    local plugins = running()
    for _, readeck in ipairs(plugins) do
        if readeck.cancelOAuthPolling then readeck:cancelOAuthPolling() end
        for key, value in pairs(changes) do readeck[key] = value end
        readeck:saveSettings()
    end
    if #plugins == 0 then
        local file = settingsFile()
        local settings = file:readSetting("readeck", {})
        for key, value in pairs(changes) do settings[key] = value end
        file:saveSetting("readeck", settings)
        file:flush()
    end
    local saved = settingsFile():readSetting("readeck", {})
    for _, key in ipairs(KEYS) do
        if changes[key] ~= nil and saved[key] ~= changes[key] then return false, "settings" end
    end
    return true
end

-- Readeck can delete files in its folder, so it gets one of its own: the
-- chosen folder when it holds nothing but articles, otherwise one inside it.
function Setup.folderFor(chosen)
    chosen = chosen:gsub("(.)/+$", "%1")
    if chosen:match("[^/]*$") == Setup.FOLDER then return chosen end
    if lfs.attributes(chosen, "mode") == "directory" then
        for entry in lfs.dir(chosen) do
            if entry ~= "." and entry ~= ".." and not entry:find("[rd-id_", 1, true) then
                return (chosen == "/" and "" or chosen) .. "/" .. Setup.FOLDER
            end
        end
    end
    return chosen
end

-- Screens --------------------------------------------------------------------

local NOTICES = {
    no_address = "Enter the address of your Readeck server.",
    no_answer = "Nothing answers at this address. Check it, and that Readeck is running. Its usual port is 8000.",
    not_readeck = "This address answers, but it is not a Readeck that can sign in apps. Readeck's usual port is 8000.",
    unexpected = "Readeck gave an unexpected answer. Try again, or use a code.",
    refused = "Readeck refused this username or password.",
    declined = "The code was declined in Readeck.",
    expired = "The code ran out. Ask for a new one.",
}

function Setup.notice(found)
    if found.result == "found" then
        return string.format("Readeck%s answers at this address.", found.version and " " .. found.version or "")
    end
    return NOTICES[found.result] or NOTICES.unexpected
end

local function shortPath(path)
    return require("apps/filemanager/filemanagerutil").abbreviate(path)
end

local run_count = 0
-- fn runs as a background task. Each run has its own name: one that was
-- cancelled can take a second to end, and must not hold back the next.
local function inBackground(plugin, fn)
    local Async = require("st_async")
    require("ui/network/manager"):runWhenConnected(function()
        run_count = run_count + 1
        Async:run(plugin, "readeck_setup_" .. run_count, nil, function() fn(Async) end)
    end)
end

local function lookFor(plugin, form, then_do)
    if not form.server then
        form.notice = NOTICES.no_address
        return then_do()
    end
    inBackground(plugin, function(Async)
        local close = require("st_readeck").busy(Async, "Looking for Readeck at " .. form.server .. "…")
        local found = Async:await(function() return Setup.check(form.server) end, 60)
        close()
        form.notice = Setup.notice(found)
        then_do()
    end)
end

local function finish(plugin, form, signed_in)
    local Installer = require("st_readeck")
    local ok, what = Setup.save(Setup.changes(form, signed_in, os.time()))
    if not ok then
        plugin.log:warn("readeck_setup_not_saved", { reason = what })
        form.notice = what == "folder" and "The articles folder could not be made. Choose another one."
            or "The settings could not be saved. Check the free space on this device."
        return Setup.showForm(plugin, form)
    end
    plugin.log:info("readeck_set_up", { signed_in = signed_in ~= nil })
    local text = signed_in and "Signed in to Readeck." or "Readeck's settings are saved. It is not signed in yet: choose "
        .. "Storyteller > Set up Readeck when you are ready."
    if not signed_in and form.signed_in and form.server == form.saved_server then text = "Readeck's settings are saved." end
    text = text .. "\n\nArticles go to: " .. shortPath(form.directory)
    if signed_in then text = text .. "\n\nTo fetch them, choose Readeck > Synchronize articles with server." end
    if Installer.restart_needed then
        Installer.askRestart(text .. "\n\nRestart KOReader now to start using Readeck?")
    else
        Installer.show(text)
    end
end

-- Waits for the owner to approve the code on another device.
local function waitForApproval(plugin, form, asked)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local code = asked.code
    local shown_code = #code.user_code == 8 and code.user_code:sub(1, 4) .. "-" .. code.user_code:sub(5) or code.user_code
    inBackground(plugin, function(Async)
        local dialog, close
        local cancelled = false
        dialog = ButtonDialog:new{
            title = string.format("%sOn your phone or computer, open:\n%s\n\nSign in to Readeck there and enter this code:\n%s"
                .. "\n\nWaiting for your approval…", asked.why and asked.why .. "\n\n" or "", code.address, shown_code),
            dismissable = false,
            buttons = { {
                { text = "Cancel", callback = function()
                    cancelled = true
                    close()
                    form.notice = nil
                    Setup.showForm(plugin, form)
                end },
                { text = "Show QR code", enabled = code.address_with_code ~= nil, callback = function()
                    local Screen = require("device").screen
                    UIManager:show(require("ui/widget/qrmessage"):new{
                        text = code.address_with_code, width = Screen:getWidth(), height = Screen:getHeight(),
                    })
                end },
            } },
        }
        close = Async:trackWidget(dialog)
        UIManager:show(dialog)
        local deadline = os.time() + code.lifetime
        local collected = { result = "waiting" }
        while collected.result == "waiting" and not cancelled do
            Async:sleep(code.interval)
            if cancelled then return end
            if os.time() >= deadline then collected = { result = "expired" } break end
            collected = Async:await(function() return Setup.collect(form.server, code) end, 60)
            if collected.kind then collected = { result = "waiting" } end
        end
        if cancelled then return end
        close()
        plugin.log:info("readeck_code", { result = collected.result })
        if collected.result == "signed_in" then
            collected.info = asked.info
            return finish(plugin, form, collected)
        end
        form.notice = Setup.notice(collected)
        Setup.showForm(plugin, form)
    end)
end

local function useCode(plugin, form)
    inBackground(plugin, function(Async)
        local close = require("st_readeck").busy(Async, "Asking Readeck for a code…")
        local asked = Async:await(function() return Setup.requestCode(form.server) end, 90)
        close()
        if asked.result == "waiting" then return waitForApproval(plugin, form, asked) end
        form.notice = Setup.notice(asked)
        Setup.showForm(plugin, form)
    end)
end

local function askPassword(plugin, form, title)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function submit()
        local typed = dialog:getFields()
        form.username = typed[1]:match("^%s*(.-)%s*$")
        if form.username == "" or typed[2] == "" then
            return require("st_readeck").show("Enter your Readeck username and password.")
        end
        UIManager:close(dialog)
        inBackground(plugin, function(Async)
            local close = require("st_readeck").busy(Async, "Signing in to Readeck…")
            local answer = Async:await(function() return Setup.signIn(form.server, form.username, typed[2]) end, 150)
            close()
            plugin.log:info("readeck_sign_in", { result = answer.result })
            if answer.result == "signed_in" then return finish(plugin, form, answer) end
            if answer.result == "refused" then return askPassword(plugin, form, NOTICES.refused) end
            if answer.result == "needs_code" then
                answer.why = "Readeck asks for more than the password."
                return waitForApproval(plugin, form, answer)
            end
            form.notice = Setup.notice(answer)
            Setup.showForm(plugin, form)
        end)
    end
    dialog = MultiInputDialog:new{
        title = title or "Sign in to Readeck",
        fields = {
            { description = "Readeck username", text = form.username or "" },
            { description = string.format("Readeck password. It is sent only to %s%s, and is not saved here.",
                form.server, form.server:match("^https://") and "" or ", not encrypted"),
                text = "", text_type = "password" },
        },
        focused_field_idx = filled(form.username) and 2 or 1,
        buttons = { {
            { text = "Cancel", id = "close", callback = function()
                UIManager:close(dialog)
                Setup.showForm(plugin, form)
            end },
            { text = "Sign in", callback = submit },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local function editAddress(plugin, form)
    local InputDialog = require("ui/widget/inputdialog")
    local UIManager = require("ui/uimanager")
    local dialog
    dialog = InputDialog:new{
        title = "Readeck address",
        input = form.server or "http://",
        input_hint = "http://192.168.1.20:8000",
        buttons = { {
            { text = "Cancel", id = "close", callback = function()
                UIManager:close(dialog)
                Setup.showForm(plugin, form)
            end },
            { text = "OK", is_enter_default = true, callback = function()
                local server = Setup.cleanAddress(plugin.config, dialog:getInputText())
                if not server then
                    return require("st_readeck").show("This is not an address. Enter one like http://192.168.1.20:8000.")
                end
                UIManager:close(dialog)
                form.server = server
                lookFor(plugin, form, function() Setup.showForm(plugin, form) end)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local function chooseFolder(plugin, form)
    local chosen = false
    local UIManager = require("ui/uimanager")
    local PathChooser = require("ui/widget/pathchooser")
    local start = form.directory
    while start ~= "/" and start ~= "" and lfs.attributes(start, "mode") ~= "directory" do
        start = start:match("^(.*)/[^/]*$") or ""
    end
    UIManager:show(PathChooser:new{
        select_file = false,
        show_files = false,
        path = start ~= "" and start or "/",
        onConfirm = function(path)
            chosen = true
            form.directory = Setup.folderFor(path)
            -- The chooser is still open at this point.
            UIManager:nextTick(function() Setup.showForm(plugin, form) end)
        end,
        close_callback = function()
            -- Also called when a folder was chosen.
            UIManager:nextTick(function() if not chosen then Setup.showForm(plugin, form) end end)
        end,
    })
end

-- Every value it will save, each on a button that changes it.
function Setup.showForm(plugin, form)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function row(text, action)
        return { {
            text = text, align = "left", font_bold = false,
            callback = function()
                UIManager:close(dialog)
                action()
            end,
        } }
    end
    local function toggle(key)
        return function()
            form[key] = not form[key]
            Setup.showForm(plugin, form)
        end
    end
    local buttons = {
        row("Address: " .. (form.server or "not set"), function() editAddress(plugin, form) end),
    }
    -- What is already set stays with Readeck's own menu.
    if form.first_time or not filled(form.saved_directory) then
        buttons[#buttons + 1] = row("Articles folder: " .. shortPath(form.directory),
            function() chooseFolder(plugin, form) end)
    end
    if form.first_time then
        buttons[#buttons + 1] = row(form.keep_finished and "Finished articles: stay on this device"
            or "Finished articles: archived and removed at a sync", toggle("keep_finished"))
        buttons[#buttons + 1] = row(form.sync_progress and "Reading progress: synced with Readeck"
            or "Reading progress: not synced", toggle("sync_progress"))
    end
    local ready = form.server ~= nil
    buttons[#buttons + 1] = {
        { text = "Use a code", enabled = ready, callback = function()
            UIManager:close(dialog)
            useCode(plugin, form)
        end },
        { text = "Sign in", enabled = ready, callback = function()
            UIManager:close(dialog)
            askPassword(plugin, form)
        end },
    }
    buttons[#buttons + 1] = {
        { text = "Cancel", callback = function()
            UIManager:close(dialog)
            require("st_readeck").offerRestart()
        end },
        { text = "Save without signing in", enabled = ready, callback = function()
            UIManager:close(dialog)
            finish(plugin, form)
        end },
    }
    dialog = ButtonDialog:new{
        title = "Set up Readeck\n\n" .. (form.notice and form.notice .. "\n\n" or "")
            .. "Tap a line to change it. Nothing is saved until you sign in or save.",
        buttons = buttons,
        dismissable = false,
    }
    UIManager:show(dialog)
end

function Setup.newForm(plugin, current)
    local home = require("apps/filemanager/filemanagerutil").getHomeFolder()
    home = require("ffi/util").realpath(home) or home
    return {
        first_time = not current.configured,
        signed_in = current.signed_in,
        saved_server = current.server_url,
        saved_directory = current.directory,
        server = filled(current.server_url) and current.server_url
            or Setup.addressBeside(plugin.config:get("server_url")),
        username = plugin.config:get("username"),
        directory = filled(current.directory) and current.directory
            or (home == "/" and "" or home) .. "/" .. Setup.FOLDER,
        -- The Readeck plugin's own defaults are the other way round: a sync
        -- would remove finished articles, and send no progress.
        keep_finished = true,
        sync_progress = true,
    }
end

-- plugin is the Storyteller plugin instance.
function Setup.open(plugin)
    local current = Setup.current()
    local form = Setup.newForm(plugin, current)
    local function start()
        lookFor(plugin, form, function() Setup.showForm(plugin, form) end)
    end
    if not current.configured then return start() end
    require("ui/uimanager"):show(require("ui/widget/confirmbox"):new{
        text = string.format("Readeck is already set up on this device.\n\nAddress: %s\nSign-in: %s\n\n"
            .. "Change the address or sign in again? What is there now stays until the new sign-in works.",
            filled(current.server_url) and current.server_url or "not set",
            filled(current.auth_token) and "API token" or current.signed_in and "yes" or "none"),
        ok_text = "Change",
        cancel_text = "Keep",
        ok_callback = start,
    })
end

return Setup
