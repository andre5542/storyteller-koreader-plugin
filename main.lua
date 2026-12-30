-- SPDX-License-Identifier: AGPL-3.0-or-later

local ConfirmBox = require("ui/widget/confirmbox")
local Dispatcher = require("dispatcher")
local Http = require("st_http")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ButtonDialog = require("ui/widget/buttondialog")
local _ = require("gettext")

local Annotations = require("st_annotations")
local LibraryAnnotations = require("st_library_annotations")
local Api = require("st_api")
local Auth = require("st_auth")
local Browser = require("st_browser")
local Config = require("st_config")
local Downloader = require("st_downloader")
local Log = require("st_log")
local Stats = require("st_stats")
local Sync = require("st_sync")
local Models = require("st_models")
local ReadeckInstaller = require("st_readeck")
local Update = require("st_update")

local Storyteller = WidgetContainer:extend{
    name = "storyteller",
    is_doc_only = false,
}

local function show(text)
    UIManager:show(InfoMessage:new{ text = text })
end

function Storyteller:init()
    self.config = Config:open()
    self.log = Log
    self.log:setConfig(self.config)
    self.http = Http:new(self.config, self.log)
    self.api = Api:new(self.http)
    self.auth = Auth:new(self)
    self.downloader = Downloader:new(self)
    self.browser = Browser:new(self)
    self.sync = Sync:new(self)
    self.annotations = Annotations:new(self)
    self.library_annotations = LibraryAnnotations:new(self)
    self.stats = Stats:new(self)
    -- KOReader started, or came back from a book, with Wi-Fi already on.
    UIManager:scheduleIn(5, function() self.sync:sendWaitingPlaces() end)
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function Storyteller:onDispatcherRegisterActions()
    Dispatcher:registerAction("storyteller_library", {
        category = "none",
        event = "StorytellerLibrary",
        title = _("Library (books on this device)"),
        general = true,
    })
    Dispatcher:registerAction("storyteller_connection_test", {
        category = "none",
        event = "StorytellerConnectionTest",
        title = _("Test Storyteller connection"),
        general = true,
    })
    Dispatcher:registerAction("storyteller_push_progress", {
        category = "none",
        event = "StorytellerPushProgress",
        title = _("Push Storyteller reading position"),
        reader = true,
    })
    Dispatcher:registerAction("storyteller_fetch_progress", {
        category = "none",
        event = "StorytellerFetchProgress",
        title = _("Fetch Storyteller reading position"),
        reader = true,
    })
    Dispatcher:registerAction("storyteller_sync_annotations", {
        category = "none",
        event = "StorytellerSyncAnnotations",
        title = _("Sync Storyteller highlights and bookmarks"),
        reader = true,
    })
end

function Storyteller:isDocumentOpen()
    return self.ui and self.ui.document and self.ui.document.file
end

function Storyteller:addToMainMenu(menu_items)
    menu_items.storyteller = {
        text = _("Storyteller"),
        sorting_hint = "tools",
        sub_item_table = self:getMenuItems(),
        sub_item_table_func = function()
            return self:getMenuItems()
        end,
    }
end

function Storyteller:getMenuItems()
    self.config:repairAuthState()
    if not self.config:isLoggedIn() then
        return {
            self:libraryMenuItem(),
            {
                text = _("Set server URL"),
                callback = function()
                    self:promptServerUrl()
                end,
            },
            {
                text = _("Link device"),
                callback = function()
                    self.auth:start()
                end,
                separator = true,
            },
            self:connectionTestMenuItem(true),
            self:readeckMenuItem(),
            self:readeckSetupMenuItem(),
            self:updateMenuItem(),
        }
    end
    return {
        self:libraryMenuItem(),
        {
            text = _("Browse books"),
            callback = function()
                self.browser:open()
            end,
        },

        {
            text = _("Push reading position"),
            enabled_func = function() return self:isDocumentOpen() end,
            select_enabled_func = function() return self:isDocumentOpen() end,
            callback = function()
                self.sync:manualPush()
            end,
        },
        {
            text = _("Fetch reading position"),
            enabled_func = function() return self:isDocumentOpen() end,
            select_enabled_func = function() return self:isDocumentOpen() end,
            callback = function()
                self.sync:manualFetch()
            end,
        },
        {
            text = _("Undo sync choice"),
            help_text = _("Goes back to the place the last sync left behind: yours after \"Use server\", the other device's after \"Keep local and sync\" or \"Do nothing\". Choose it again to return."),
            enabled_func = function() return self.sync:canUndoChoice() end,
            select_enabled_func = function() return self.sync:canUndoChoice() end,
            callback = function()
                self.sync:undoChoice()
            end,
        },
        {
            text = _("Auto-sync"),
            checked_func = function()
                return self.config:get("sync_enabled") == true
            end,
            callback = function()
                local enabled = not self.config:get("sync_enabled")
                self.config:set("sync_enabled", enabled)
                if enabled then
                    self.sync:startAuto()
                else
                    self.sync:stopAuto(false)
                end
            end,
        },
        {
            text = _("Sync highlights and bookmarks now"),
            enabled_func = function() return self:isDocumentOpen() end,
            select_enabled_func = function() return self:isDocumentOpen() end,
            callback = function()
                self.annotations:sync(true)
            end,
        },
        {
            text = _("Sync highlights for all books"),
            help_text = _("Brings highlights, notes and bookmarks from your other devices into every book downloaded from Storyteller, without opening them. New highlights made here are sent when you open their book."),
            callback = function()
                self.library_annotations:syncAll()
            end,
        },
        {
            text = _("Sync highlights and bookmarks automatically"),
            checked_func = function()
                return self.config:get("annotations_enabled", true) ~= false
            end,
            callback = function()
                local enabled = self.config:get("annotations_enabled", true) == false
                self.config:set("annotations_enabled", enabled)
                if enabled and self:isDocumentOpen() then
                    self.annotations:onReaderReady()
                else
                    self.annotations:onSuspend()
                end
            end,
        },
        {
            text = _("Send reading time to Storyteller"),
            help_text = _("Counts time spent reading books downloaded from Storyteller and sends it to servers that show reading and listening stats."),
            checked_func = function()
                return self.config:get("stats_enabled", true) ~= false
            end,
            callback = function()
                local enabled = self.config:get("stats_enabled", true) == false
                if not enabled then self.stats:stop() end
                self.config:set("stats_enabled", enabled)
                if enabled and self:isDocumentOpen() then
                    self.stats:onReaderReady()
                end
            end,
        },
        {
            text_func = function()
                return string.format("Preferred download format (%s)",
                    Models.formatLabel(self.config:get("preferred_format", "ebook")))
            end,
            callback = function()
                self:showFormatMenu()
            end,
        },
        {
            text_func = function()
                return string.format("Log verbosity (%s)", self.config:get("log_verbosity", "warn"))
            end,
            callback = function()
                self:showLogVerbosityMenu()
            end,
        },
        self:connectionTestMenuItem(false),
        {
            text = _("Unlink device"),
            callback = function()
                self:confirmUnlink()
            end,
            separator = true,
        },
        self:readeckMenuItem(),
        self:readeckSetupMenuItem(),
        self:updateMenuItem(),
    }
end

-- The library view loads its UI code only when first opened.
function Storyteller:getLibrary()
    if not self.library then
        self.library = require("st_library"):new(self)
    end
    return self.library
end

function Storyteller:libraryMenuItem()
    return {
        text = _("Library"),
        help_text = _("The books on this device as a grid of covers or a list, sorted and filtered like CrossPoint's Library. Works offline; books from Storyteller show Storyteller's details."),
        callback = function()
            self:getLibrary():open()
        end,
    }
end

function Storyteller:connectionTestMenuItem(separator)
    return {
        text = _("Test connection"),
        help_text = _("Checks Wi-Fi, the server address, the Storyteller server, storyteller.local on port 8001 and this device's link, the same steps as the X3's self-test, and says which step fails and what to try."),
        callback = function()
            self:openConnectionTest()
        end,
        separator = separator,
    }
end

function Storyteller:openConnectionTest()
    require("st_selftest").open(self)
end

function Storyteller:updateMenuItem()
    return {
        text_func = function()
            return string.format("Plugin updates (version %s)", Update:currentVersion())
        end,
        sub_item_table = {
            {
                text = _("Check for updates now"),
                keep_menu_open = true,
                callback = function()
                    self:checkForUpdates(false)
                end,
            },
            {
                text = _("Check once a day on Wi-Fi"),
                checked_func = function()
                    return self.config:get("update_auto", false) == true
                end,
                callback = function()
                    self.config:set("update_auto", not self.config:get("update_auto", false))
                end,
            },
        },
    }
end

function Storyteller:readeckMenuItem()
    return {
        text_func = function()
            return ReadeckInstaller:menuText()
        end,
        help_text = _("Installs or updates the Readeck plugin, which brings the web articles saved on a Readeck server to this device. It has its own menu, next to Storyteller's."),
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            ReadeckInstaller.open(self, touchmenu_instance)
        end,
    }
end

function Storyteller:readeckSetupMenuItem()
    return {
        text = _("Set up Readeck"),
        help_text = _("Fills in the Readeck plugin's server address, starting from Storyteller's, and signs it in. Shows everything before it saves."),
        enabled_func = function() return ReadeckInstaller:installed() ~= nil end,
        select_enabled_func = function() return ReadeckInstaller:installed() ~= nil end,
        callback = function()
            require("st_readeck_setup").open(self)
        end,
    }
end

local UPDATE_ERRORS = {
    no_repo = "No update source is set for this copy of the plugin yet.",
    no_release = "No plugin release has been published yet.",
    no_asset = "The latest release has no plugin zip attached.",
    http_error = "GitHub did not answer the update check.",
    network_error = "Could not reach GitHub. Check the Wi-Fi connection.",
    timeout = "The update check took too long. Try again later.",
}

function Storyteller:checkForUpdates(silent)
    local Async = require("st_async")
    local NetworkMgr = require("ui/network/manager")
    local function run()
        Async:run(self, "update_check", nil, function()
            local close
            if not silent then
                local msg = InfoMessage:new{ text = _("Checking for plugin updates…") }
                UIManager:show(msg)
                close = Async:trackWidget(msg)
            end
            local latest = Async:await(function()
                return Update:fetchLatest(self.config)
            end, 60)
            if close then close() end
            self.config:set("update_last_check", os.time())
            if not latest or not latest.ok then
                if not silent then
                    show(UPDATE_ERRORS[latest and latest.kind] or "The update check failed.")
                end
                return
            end
            local current = Update:currentVersion()
            if not Update.isNewer(latest.tag, current) then
                if not silent then
                    show(string.format("The Storyteller plugin is up to date (version %s).", current))
                end
                return
            end
            UIManager:show(ConfirmBox:new{
                text = string.format("Storyteller plugin %s is available. You have %s.\n\nUpdate now?",
                    latest.tag, current),
                ok_text = _("Update"),
                ok_callback = function()
                    self:installUpdate(latest)
                end,
            })
        end)
    end
    if silent then
        run()
    else
        NetworkMgr:runWhenOnline(run)
    end
end

function Storyteller:installUpdate(latest)
    local Async = require("st_async")
    local DataStorage = require("datastorage")
    Async:run(self, "update_install", nil, function()
        local msg = InfoMessage:new{ text = _("Downloading the plugin update…") }
        UIManager:show(msg)
        local close = Async:trackWidget(msg)
        local zip_path = DataStorage:getDataDir() .. "/storyteller-update.zip"
        local result = Async:await(function()
            return Update:download(latest.asset_url, zip_path, latest.asset_size)
        end, 300)
        close()
        if not result or not result.ok then
            os.remove(zip_path)
            show(UPDATE_ERRORS[result and result.kind] or "The update download failed. Nothing was changed.")
            return
        end
        local ok, err = Update:install(zip_path)
        if not ok then
            self.log:warn("update_install_failed", { reason = tostring(err) })
            show("The update could not be installed, so the current version stays: " .. tostring(err))
            return
        end
        self.log:info("update_installed", { version = latest.tag })
        UIManager:show(ConfirmBox:new{
            text = string.format("Updated to %s. Restart KOReader now to start using it?", latest.tag),
            ok_text = _("Restart"),
            ok_callback = function()
                UIManager:restartKOReader()
            end,
        })
    end)
end

function Storyteller:saveServerUrl(input, after)
    local normalized, err = self.config:normalizeServerUrl(input)
    if not normalized or err then
        show("Invalid Storyteller server URL.")
        if after then after(false) end
        return
    end
    local function save()
        if self.config:get("server_url") ~= (normalized ~= "" and normalized or nil) then
            self.auth:clear()
            self.auth:closeDialog()
            self.sync:stopAuto(false)
        end
        local saved = self.config:setServerUrl(normalized)
        if after then
            after(saved ~= nil)
        end
    end
    if normalized:match("^http://") then
        UIManager:show(ConfirmBox:new{
            text = "This Storyteller server URL uses HTTP. Traffic and tokens will not be encrypted.",
            ok_text = _("Continue"),
            ok_callback = save,
            cancel_callback = function()
                if after then after(false) end
            end,
        })
    else
        save()
    end
end

function Storyteller:promptServerUrl(after)
    local dialog
    dialog = InputDialog:new{
        title = _("Storyteller server URL"),
        input = self.config:get("server_url") or "",
        input_hint = "http://storyteller.local:8001",
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                        if after then after(false) end
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local input = dialog:getInputText()
                        UIManager:close(dialog)
                        self:saveServerUrl(input, after)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function Storyteller:showFormatMenu()
    local dialog
    dialog = ButtonDialog:new{
        title = _("Preferred download format"),
        buttons = {
            {{
                text = _("Read Aloud"),
                callback = function()
                    self.config:set("preferred_format", "readaloud")
                    UIManager:close(dialog)
                end,
            }},
            {{
                text = _("Standard EPUB"),
                callback = function()
                    self.config:set("preferred_format", "ebook")
                    UIManager:close(dialog)
                end,
            }},
        },
    }
    UIManager:show(dialog)
end

function Storyteller:showLogVerbosityMenu()
    local dialog
    dialog = ButtonDialog:new{
        title = _("Log verbosity"),
        buttons = {
            {{
                text = _("Error"),
                callback = function()
                    self.config:set("log_verbosity", "error")
                    UIManager:close(dialog)
                end,
            }},
            {{
                text = _("Warn"),
                callback = function()
                    self.config:set("log_verbosity", "warn")
                    UIManager:close(dialog)
                end,
            }},
            {{
                text = _("Info"),
                callback = function()
                    self.config:set("log_verbosity", "info")
                    UIManager:close(dialog)
                end,
            }},
        },
    }
    UIManager:show(dialog)
end

function Storyteller:confirmUnlink()
    UIManager:show(ConfirmBox:new{
        text = _("Unlink this device from Storyteller?"),
        ok_text = _("Unlink"),
        ok_callback = function()
            self.auth:clear()
            self.auth:closeDialog()
            self.sync:stopAuto(false)
            if self.config:clearAuth() then show("Device unlinked.") end
        end,
    })
end

function Storyteller:onReaderReady()
    self.sync:startAuto()
    self.annotations:onReaderReady()
    self.stats:onReaderReady()
end

function Storyteller:onCloseDocument()
    self.sync:onCloseDocument()
    self.annotations:onCloseDocument()
    self.stats:onCloseDocument()
end

function Storyteller:onSuspend()
    self.sync:onSuspend()
    self.annotations:onSuspend()
    self.stats:onSuspend()
end

function Storyteller:onResume()
    self.sync:onResume()
    self.annotations:onResume()
    self.stats:onResume()
end

function Storyteller:onAnnotationsModified()
    self.annotations:onAnnotationsModified()
end

function Storyteller:onSaveSettings()
    self.annotations:onSaveSettings()
end

function Storyteller:onNetworkConnected()
    self.sync:onNetworkConnected()
    self.annotations:onNetworkConnected()
    self.stats:onNetworkConnected()
    if Update:shouldAutoCheck(self.config) then
        self:checkForUpdates(true)
    end
end

function Storyteller:onPageUpdate(page)
    self.sync:onPageUpdate(page)
    self.stats:onPageUpdate()
end

function Storyteller:onStorytellerPushProgress()
    self.sync:manualPush()
end

function Storyteller:onStorytellerFetchProgress()
    self.sync:manualFetch()
end

function Storyteller:onStorytellerLibrary()
    self:getLibrary():open()
    return true
end

function Storyteller:onStorytellerConnectionTest()
    self:openConnectionTest()
    return true
end

function Storyteller:onStorytellerSyncAnnotations()
    self.annotations:sync(true)
end

function Storyteller:onCloseWidget()
    if self.library and self.library.menu then
        UIManager:close(self.library.menu)
    end
    self.api:cancel()
    if self.library then self.api:cancel(self.library) end
    self.api:cancel(self.browser)
    self.api:cancel(self.downloader)
    require("st_async"):cancel(self, "connection_test")
    self.config:flush()
    if self.auth then
        self.auth:clear()
        self.auth:closeDialog()
    end
    if self.sync then
        self.sync:stopAuto(false)
    end
    if self.annotations then
        self.annotations:onSuspend()
    end
    if self.stats then
        self.stats:stop()
    end
end

return Storyteller
