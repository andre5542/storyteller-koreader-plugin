-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Connection test: the same network steps as CrossInk's self-test on the X3
-- (Wi-Fi, the Storyteller server, storyteller.local on port 8001), plus the
-- device link, which the X3 checks elsewhere. Each step says what it found
-- and, when it fails, what to try. The checks themselves need no KOReader UI,
-- so tests/selftest.lua runs them with fakes; the screen is built on demand.

local SelfTest = {}

-- The X3 probes this fixed address too (SelfTestActivity::LOCAL_SERVER_URL).
SelfTest.LOCAL_SERVER_URL = "http://storyteller.local:8001"
-- No answer within this time counts as unreachable (the X3 waits 6 s).
SelfTest.TIMEOUT = 6
SelfTest.REPORT_NAME = "storyteller-selftest.txt"

SelfTest.STEPS = { "wifi", "server_url", "server", "local_server", "sign_in" }
SelfTest.LABELS = {
    wifi = "Wi-Fi",
    server_url = "Server address",
    server = "Storyteller server",
    local_server = "storyteller.local (port 8001)",
    sign_in = "Device link",
}
SelfTest.RESULT_LABELS = { pass = "Pass", warn = "Warning", fail = "Fail", skip = "Skipped" }
-- Fixed English tags, so the report is easy to search, like the X3's.
SelfTest.RESULT_TAGS = { pass = "PASS", warn = "WARN", fail = "FAIL", skip = "SKIP" }

local HINTS = {
    wifi_off = "Turn Wi-Fi on (top menu, network icon), then run the test again.",
    no_server_url = "Set the address in Storyteller > Set server URL, for example http://storyteller.local:8001.",
    dns = "The device can't find this name on the network. Try the server's IP address instead, like http://192.168.1.20:8001.",
    refused = "Something is at that address, but nothing answers on that port. Check that Storyteller is running and that the port in the address is right.",
    timeout = "Nothing answered. Check that the server is on, and that this device is on the same network as the server.",
    unreachable = "This device has no route to that address. Check that it is on the same network as the server.",
    tls = "The secure connection failed. Check the server's certificate, or try the http:// address if your server offers one.",
    network = "The connection failed. Check the address, then run the test again.",
    server_error = "The server answered with an error. Restart Storyteller, or look at its logs.",
    local_dns = "This device can't find storyteller.local. That is fine while the server address above works; otherwise use the server's IP address.",
    local_down = "Nothing answers at storyteller.local:8001. That is fine while the server address above works.",
    not_linked = "Use Storyteller > Link device to link this device.",
    link_refused = "The server no longer accepts this device's link. Use Unlink device, then Link device again.",
    link_denied = "The server refused this account. Check in Storyteller's web app that the account is still allowed to read.",
    not_storyteller = "The address answers, but not like a Storyteller server. Check that it points at Storyteller and not another app on the same machine.",
}
SelfTest.HINTS = HINTS

local function classifyNetworkError(result)
    if result.kind == "timeout" then return "timeout" end
    local message = string.lower(tostring(result.status_line or ""))
    if message:find("host not found", 1, true) or message:find("name or service", 1, true)
            or message:find("name resolution", 1, true) or message:find("nodename", 1, true)
            or message:find("not known", 1, true) then
        return "dns"
    end
    if message:find("refused", 1, true) then return "refused" end
    if message:find("timeout", 1, true) or message:find("timed out", 1, true) then return "timeout" end
    if message:find("unreachable", 1, true) or message:find("no route", 1, true) then return "unreachable" end
    if message:find("ssl", 1, true) or message:find("certificate", 1, true)
            or message:find("handshake", 1, true) then
        return "tls"
    end
    return "network"
end
SelfTest.classifyNetworkError = classifyNetworkError

local NETWORK_DETAILS = {
    dns = "Name not found",
    refused = "Connection refused",
    timeout = string.format("No answer within %d s", SelfTest.TIMEOUT),
    unreachable = "No route to the server",
    tls = "Secure connection failed",
    network = "Connection failed",
}

-- deps: config, http (st_http), api (st_api), network (KOReader's NetworkMgr),
-- clock (optional, returns seconds as a float, for the answer time).
function SelfTest:new(deps)
    local obj = {
        config = deps.config,
        http = deps.http,
        api = deps.api,
        network = deps.network,
        clock = deps.clock or os.clock,
        on_step = deps.on_step,
        await = deps.await,
    }
    setmetatable(obj, { __index = self })
    return obj
end

local function row(id, result, detail, hint)
    return { id = id, label = SelfTest.LABELS[id], result = result, detail = detail or "", hint = hint }
end

function SelfTest:checkWifi()
    local network = self.network
    local on = network and network.isWifiOn and network:isWifiOn()
    local connected = on and network.isConnected and network:isConnected()
    if not connected then
        return row("wifi", "fail", on and "Wi-Fi is on but not connected" or "Wi-Fi is off", HINTS.wifi_off)
    end
    local ssid
    if network.getCurrentNetwork then
        local ok, current = pcall(network.getCurrentNetwork, network)
        if ok and type(current) == "table" and type(current.ssid) == "string" and current.ssid ~= "" then
            ssid = current.ssid
        end
    end
    return row("wifi", "pass", ssid and ("Connected to " .. ssid) or "Connected")
end

function SelfTest:serverUrl()
    local url = self.config:get("server_url")
    if type(url) ~= "string" or url == "" then return nil end
    local normalized = self.config.normalizeServerUrl and self.config:normalizeServerUrl(url)
    return (normalized and normalized ~= "") and normalized or url
end

function SelfTest:checkServerUrl()
    local url = self:serverUrl()
    if not url then return row("server_url", "fail", "Not set", HINTS.no_server_url) end
    return row("server_url", "pass", url)
end

-- Any answer, even a redirect to the sign-in page or a 404, proves the
-- server is up, as on the X3. Redirects are not followed.
function SelfTest:probe(url)
    local http, clock = self.http, self.clock
    local function timed()
        local started = clock()
        local result = http:request{
            url = url,
            method = "GET",
            authenticated = false,
            timeout_block = SelfTest.TIMEOUT,
            timeout_total = SelfTest.TIMEOUT + 2,
        }
        if type(result) == "table" then
            -- Only what the screen needs crosses back from the child process.
            return { status = result.status, kind = result.kind, status_line = result.status_line,
                elapsed = clock() - started }
        end
        return { kind = "network_error" }
    end
    -- In KOReader the request runs in a child process (await), so the time
    -- measured is the answer's, not the wait for the child.
    local result = self.await and self.await(timed, SelfTest.TIMEOUT + 10) or timed()
    if type(result) ~= "table" then return { answered = false, problem = "network" } end
    local ms = math.floor((tonumber(result.elapsed) or 0) * 1000 + 0.5)
    if type(result.status) == "number" then
        return { answered = true, status = result.status, ms = ms }
    end
    return { answered = false, problem = classifyNetworkError(result) }
end

local function answeredDetail(probe)
    return string.format("Answered HTTP %d in %d ms", probe.status, probe.ms or 0)
end

function SelfTest:checkServer(rows)
    if rows.wifi.result ~= "pass" then return row("server", "skip", "Needs Wi-Fi") end
    local url = self:serverUrl()
    if not url then return row("server", "skip", "Needs a server address") end
    local probe = self:probe(url)
    if not probe.answered then
        return row("server", "fail", NETWORK_DETAILS[probe.problem], HINTS[probe.problem])
    end
    if probe.status >= 500 then
        return row("server", "warn", answeredDetail(probe), HINTS.server_error)
    end
    return row("server", "pass", answeredDetail(probe))
end

local function sameServer(a, b)
    return type(a) == "string" and type(b) == "string" and a:lower() == b:lower()
end

function SelfTest:checkLocalServer(rows)
    if rows.wifi.result ~= "pass" then return row("local_server", "skip", "Needs Wi-Fi") end
    if sameServer(self:serverUrl(), SelfTest.LOCAL_SERVER_URL) then
        local server = rows.server
        return row("local_server", server.result, "Same as the server address", server.hint)
    end
    -- The Kindle only needs this when it is the configured address, so a
    -- failure here is a warning while the server address works.
    local server_ok = rows.server.result == "pass" or rows.server.result == "warn"
    local probe = self:probe(SelfTest.LOCAL_SERVER_URL)
    if not probe.answered then
        local hint
        if server_ok then
            hint = probe.problem == "dns" and HINTS.local_dns or HINTS.local_down
        else
            hint = HINTS[probe.problem]
        end
        return row("local_server", server_ok and "warn" or "fail", NETWORK_DETAILS[probe.problem], hint)
    end
    if probe.status >= 500 then
        return row("local_server", "warn", answeredDetail(probe), HINTS.server_error)
    end
    return row("local_server", "pass", answeredDetail(probe))
end

function SelfTest:checkSignIn(rows)
    if not (self.config.isLoggedIn and self.config:isLoggedIn()) then
        return row("sign_in", "fail", "This device is not linked", HINTS.not_linked)
    end
    if rows.server.result ~= "pass" and rows.server.result ~= "warn" then
        return row("sign_in", "skip", "Needs the server")
    end
    local result = self.api:getUser()
    if type(result) ~= "table" then return row("sign_in", "fail", "No answer", HINTS.network) end
    if result.ok then
        local user = type(result.data) == "table" and result.data or {}
        local name = type(user.username) == "string" and user.username ~= "" and user.username
            or self.config:get("username")
        return row("sign_in", "pass", name and ("Linked as " .. name) or "Linked")
    end
    if result.kind == "not_authenticated" then
        return row("sign_in", "fail", "The server refused the link (HTTP " .. tostring(result.status or 401) .. ")",
            HINTS.link_refused)
    end
    if result.kind == "permission_denied" then
        return row("sign_in", "fail", "The server refused the account (HTTP 403)", HINTS.link_denied)
    end
    if result.kind == "decode_error" or result.kind == "handled_error" or result.kind == "http_error" then
        local status = result.status and (" (HTTP " .. tostring(result.status) .. ")") or ""
        if type(result.status) == "number" and result.status >= 500 then
            return row("sign_in", "fail", "Server error" .. status, HINTS.server_error)
        end
        return row("sign_in", "fail", "Not a Storyteller answer" .. status, HINTS.not_storyteller)
    end
    local problem = classifyNetworkError(result)
    return row("sign_in", "fail", NETWORK_DETAILS[problem], HINTS[problem])
end

local CHECKS = {
    wifi = "checkWifi",
    server_url = "checkServerUrl",
    server = "checkServer",
    local_server = "checkLocalServer",
    sign_in = "checkSignIn",
}

-- Runs every step in order and returns the rows, in order and by id.
function SelfTest:run()
    local rows = {}
    local ordered = {}
    for index, id in ipairs(SelfTest.STEPS) do
        if self.on_step then self.on_step(id, index, #SelfTest.STEPS) end
        local ok, result = pcall(self[CHECKS[id]], self, rows)
        if not ok then
            result = row(id, "fail", "The check itself failed: " .. tostring(result), HINTS.network)
        end
        rows[id] = result
        ordered[index] = result
    end
    return ordered
end

function SelfTest.counts(rows)
    local counts = { pass = 0, warn = 0, fail = 0, skip = 0 }
    for _, r in ipairs(rows) do counts[r.result] = (counts[r.result] or 0) + 1 end
    return counts
end

-- One line that says what matters: all good, or the first step that fails.
function SelfTest.headline(rows)
    for _, r in ipairs(rows) do
        if r.result == "fail" then return "Stopped at: " .. r.label .. "." end
    end
    for _, r in ipairs(rows) do
        if r.result == "warn" then return "Connected, with a warning on " .. r.label .. "." end
    end
    return "Everything answered. This device can reach Storyteller."
end

-- The text shown on the screen.
function SelfTest.formatScreen(rows)
    local lines = { SelfTest.headline(rows), "" }
    for _, r in ipairs(rows) do
        -- No indents: a wrapped line would go back to the margin anyway.
        table.insert(lines, SelfTest.RESULT_TAGS[r.result] .. " · " .. r.label)
        if r.detail ~= "" then table.insert(lines, r.detail) end
        if r.hint and (r.result == "fail" or r.result == "warn") then
            table.insert(lines, "Try: " .. r.hint)
        end
        table.insert(lines, "")
    end
    local c = SelfTest.counts(rows)
    table.insert(lines, string.format("%d pass, %d warning, %d fail, %d skipped", c.pass, c.warn, c.fail, c.skip))
    return table.concat(lines, "\n")
end

-- The saved report: the same rows, the addresses tried and a few facts about
-- the device. It never holds the token.
function SelfTest.formatReport(rows, info)
    info = info or {}
    local lines = {
        "Storyteller plugin connection test",
        "Plugin: " .. tostring(info.plugin_version or "?"),
        "KOReader: " .. tostring(info.koreader_version or "?"),
        "Device: " .. tostring(info.device or "?"),
        "Time: " .. tostring(info.time or os.date("!%Y-%m-%d %H:%M UTC")),
        "",
    }
    for _, r in ipairs(rows) do
        table.insert(lines, string.format("[%s] %s: %s", SelfTest.RESULT_TAGS[r.result], r.label, r.detail))
    end
    table.insert(lines, "")
    table.insert(lines, "Storyteller server: " .. tostring(info.server_url or "(not set)"))
    table.insert(lines, "Local server: " .. SelfTest.LOCAL_SERVER_URL)
    local c = SelfTest.counts(rows)
    table.insert(lines, string.format("Summary: %d pass, %d warning, %d fail, %d skipped",
        c.pass, c.warn, c.fail, c.skip))
    return table.concat(lines, "\n") .. "\n"
end

-- Screen ---------------------------------------------------------------------

-- Runs the test in the background (the HTTP probes run in a child process)
-- and shows the result. plugin is the Storyteller plugin instance.
function SelfTest.open(plugin)
    local Async = require("st_async")
    local UIManager = require("ui/uimanager")
    local InfoMessage = require("ui/widget/infomessage")
    local NetworkMgr = require("ui/network/manager")
    Async:run(plugin, "connection_test", nil, function()
        local progress
        local function step(id, index, total)
            if progress then UIManager:close(progress) end
            progress = InfoMessage:new{
                text = string.format("Testing the connection… (%d of %d: %s)", index, total, SelfTest.LABELS[id]),
                dismissable = false,
            }
            UIManager:show(progress)
            UIManager:forceRePaint()
        end
        local test = SelfTest:new{
            config = plugin.config,
            http = plugin.http,
            api = plugin.api,
            network = NetworkMgr,
            clock = SelfTest.wallClock(),
            on_step = step,
            await = function(fn, timeout) return Async:await(fn, timeout) end,
        }
        Async:onFinish(function() if progress then UIManager:close(progress) end end)
        local rows = test:run()
        if progress then UIManager:close(progress); progress = nil end
        local saved = SelfTest.saveReport(rows, plugin, test:serverUrl())
        SelfTest.show(plugin, rows, saved)
    end)
end

function SelfTest.wallClock()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime end
    return os.clock
end

function SelfTest.saveReport(rows, plugin, server_url)
    local ok, path = pcall(function()
        local DataStorage = require("datastorage")
        local Device = require("device")
        local Update = require("st_update")
        local has_version, Version = pcall(require, "version")
        local version = has_version and Version.getCurrentRevision and Version:getCurrentRevision() or nil
        local text = SelfTest.formatReport(rows, {
            plugin_version = Update:currentVersion(),
            koreader_version = version,
            device = Device.model,
            server_url = server_url,
        })
        local path = DataStorage:getDataDir() .. "/" .. SelfTest.REPORT_NAME
        local file = assert(io.open(path, "w"))
        assert(file:write(text))
        assert(file:close())
        return path
    end)
    if not ok then
        if plugin.log then plugin.log:warn("selftest_report_failed", { reason = tostring(path) }) end
        return nil
    end
    return path
end

function SelfTest.show(plugin, rows, report_path)
    local UIManager = require("ui/uimanager")
    local TextViewer = require("ui/widget/textviewer")
    local NetworkMgr = require("ui/network/manager")
    local text = SelfTest.formatScreen(rows)
    if report_path then
        text = text .. "\nReport saved as " .. SelfTest.REPORT_NAME .. " in KOReader's folder."
    end
    local viewer
    local function rerun()
        UIManager:close(viewer)
        SelfTest.open(plugin)
    end
    local buttons = {}
    if rows[1] and rows[1].id == "wifi" and rows[1].result == "fail" then
        table.insert(buttons, {
            id = "turn_on_wifi",
            text = "Turn on Wi-Fi and rerun",
            callback = function()
                UIManager:close(viewer)
                -- Connected is enough: a home server needs no Internet access.
                NetworkMgr:runWhenConnected(function() SelfTest.open(plugin) end)
            end,
        })
    end
    table.insert(buttons, { id = "run_again", text = "Run again", callback = rerun })
    table.insert(buttons, { id = "close", text = "Close", callback = function() UIManager:close(viewer) end })
    viewer = TextViewer:new{
        title = "Connection test",
        text = text,
        justified = false,
        buttons_table = { buttons },
    }
    UIManager:show(viewer)
    SelfTest.last_rows = rows
end

return SelfTest
