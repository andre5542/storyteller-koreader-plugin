-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Connection test checks. Plain Lua 5.1 or LuaJIT, no KOReader needed:
--   lua tests/selftest.lua
-- KOReader's network manager, the config, the HTTP client and the API are
-- small fakes; each test sets what the network and the server answer.
package.path = './?.lua;' .. package.path

local count = 0
local function test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then error(name .. '\n' .. err, 0) end
    count = count + 1
    print('ok ' .. count .. ' - ' .. name)
end
local function eq(a, b, what)
    assert(a == b, (what or 'value') .. ': ' .. tostring(a) .. ' ~= ' .. tostring(b))
end
local function has(text, part)
    assert(type(text) == 'string' and text:find(part, 1, true), tostring(text) .. ' lacks: ' .. part)
end

local SelfTest = require('st_selftest')

local SERVER = 'http://192.168.1.20:8001'
local LOCAL = SelfTest.LOCAL_SERVER_URL
local ANSWER = { ok = false, kind = 'http_error', status = 302 }
local REFUSED = { ok = false, kind = 'network_error', status_line = 'connection refused' }
local NO_NAME = { ok = false, kind = 'network_error', status_line = 'host not found' }

-- answers: url -> result of Http:request. user: result of Api:getUser.
local function setup(o)
    o = o or {}
    local data = { server_url = o.server_url == nil and SERVER or o.server_url or nil,
        access_token = (o.linked ~= false) and 'secret-token' or nil, user_id = 'u1', username = 'reader' }
    if o.server_url == false then data.server_url = nil end
    local config = {
        get = function(_, key) return data[key] end,
        isLoggedIn = function() return data.access_token ~= nil end,
        normalizeServerUrl = function(_, url) return (url:gsub('/+$', '')) end,
    }
    local requests = {}
    local answers = o.answers or { [SERVER] = ANSWER, [LOCAL] = ANSWER }
    local http = {
        request = function(_, args)
            table.insert(requests, args)
            assert(args.authenticated == false, 'probes are sent without the token')
            assert(args.timeout_block == SelfTest.TIMEOUT, 'probe uses the short timeout')
            return answers[args.url] or REFUSED
        end,
    }
    local api = { getUser = function() return o.user or { ok = true, data = { username = 'reader' } } end }
    local network = {
        isWifiOn = function() return o.wifi ~= 'off' end,
        isConnected = function() return o.wifi == nil or o.wifi == 'on' end,
        getCurrentNetwork = function() return { ssid = 'Maple House' } end,
    }
    local t = 0
    local test = SelfTest:new{ config = config, http = http, api = api, network = network,
        clock = function() t = t + 0.042; return t end }
    local rows = test:run()
    local by = {}
    for _, r in ipairs(rows) do by[r.id] = r end
    return by, rows, requests
end

test('all steps pass and say what they found', function()
    local by, rows, requests = setup()
    eq(#rows, 5)
    for _, r in ipairs(rows) do eq(r.result, 'pass', r.id) end
    eq(by.wifi.detail, 'Connected to Maple House')
    eq(by.server_url.detail, SERVER)
    eq(by.server.detail, 'Answered HTTP 302 in 42 ms')
    eq(by.sign_in.detail, 'Linked as reader')
    eq(#requests, 2)
    eq(requests[1].url, SERVER)
    eq(requests[2].url, LOCAL)
    has(SelfTest.headline(rows), 'Everything answered')
end)

test('Wi-Fi off fails first and skips the network steps', function()
    local by, rows, requests = setup{ wifi = 'off' }
    eq(by.wifi.result, 'fail')
    eq(by.wifi.detail, 'Wi-Fi is off')
    eq(by.wifi.hint, SelfTest.HINTS.wifi_off)
    eq(by.server.result, 'skip')
    eq(by.local_server.result, 'skip')
    eq(by.sign_in.result, 'skip')
    eq(#requests, 0)
    eq(SelfTest.headline(rows), 'Stopped at: Wi-Fi.')
end)

test('Wi-Fi on without a connection says so', function()
    local by = setup{ wifi = 'no-link' }
    eq(by.wifi.result, 'fail')
    eq(by.wifi.detail, 'Wi-Fi is on but not connected')
end)

test('no server address and no link', function()
    local by, rows = setup{ server_url = false, linked = false }
    eq(by.server_url.result, 'fail')
    eq(by.server_url.hint, SelfTest.HINTS.no_server_url)
    eq(by.server.result, 'skip')
    eq(by.sign_in.result, 'fail')
    eq(by.sign_in.hint, SelfTest.HINTS.not_linked)
    eq(SelfTest.headline(rows), 'Stopped at: Server address.')
end)

test('a refused connection points at the port', function()
    local by, rows = setup{ answers = { [SERVER] = REFUSED, [LOCAL] = REFUSED } }
    eq(by.server.result, 'fail')
    eq(by.server.detail, 'Connection refused')
    eq(by.server.hint, SelfTest.HINTS.refused)
    -- storyteller.local is a real failure too while the server address fails
    eq(by.local_server.result, 'fail')
    eq(by.sign_in.result, 'skip')
    eq(SelfTest.headline(rows), 'Stopped at: Storyteller server.')
end)

test('a name that does not resolve suggests the IP address', function()
    local by = setup{ answers = { [SERVER] = NO_NAME, [LOCAL] = NO_NAME } }
    eq(by.server.detail, 'Name not found')
    eq(by.server.hint, SelfTest.HINTS.dns)
end)

test('a timeout and other errors are told apart', function()
    eq(SelfTest.classifyNetworkError{ kind = 'timeout' }, 'timeout')
    -- what LuaSocket says in KOReader for a name that does not resolve
    eq(SelfTest.classifyNetworkError{ kind = 'network_error',
        status_line = 'host or service not provided, or not known' }, 'dns')
    eq(SelfTest.classifyNetworkError{ kind = 'network_error', status_line = 'Network is unreachable' }, 'unreachable')
    eq(SelfTest.classifyNetworkError{ kind = 'network_error', status_line = 'certificate verify failed' }, 'tls')
    eq(SelfTest.classifyNetworkError{ kind = 'network_error', status_line = 'closed' }, 'network')
    local by = setup{ answers = { [SERVER] = { ok = false, kind = 'timeout' } } }
    eq(by.server.detail, 'No answer within 6 s')
    eq(by.server.hint, SelfTest.HINTS.timeout)
end)

test('storyteller.local missing is only a warning while the server works', function()
    local by, rows = setup{ answers = { [SERVER] = ANSWER, [LOCAL] = NO_NAME } }
    eq(by.server.result, 'pass')
    eq(by.local_server.result, 'warn')
    eq(by.local_server.hint, SelfTest.HINTS.local_dns)
    eq(by.sign_in.result, 'pass')
    eq(SelfTest.headline(rows), 'Connected, with a warning on storyteller.local (port 8001).')
end)

test('a server error is a warning, like on the X3', function()
    local by = setup{ answers = { [SERVER] = { ok = false, kind = 'http_error', status = 502 }, [LOCAL] = ANSWER } }
    eq(by.server.result, 'warn')
    eq(by.server.hint, SelfTest.HINTS.server_error)
end)

test('when the server address is storyteller.local it is probed once', function()
    local by, _, requests = setup{ server_url = 'http://storyteller.local:8001/', answers = { [LOCAL] = NO_NAME } }
    eq(#requests, 1)
    eq(by.server.result, 'fail')
    eq(by.local_server.result, 'fail')
    eq(by.local_server.detail, 'Same as the server address')
    eq(by.local_server.hint, SelfTest.HINTS.dns)
end)

test('a refused link says to link again', function()
    local by = setup{ user = { ok = false, kind = 'not_authenticated', status = 401 } }
    eq(by.sign_in.result, 'fail')
    eq(by.sign_in.detail, 'The server refused the link (HTTP 401)')
    eq(by.sign_in.hint, SelfTest.HINTS.link_refused)
end)

test('another app at the address is named as such', function()
    local by = setup{ user = { ok = false, kind = 'decode_error', status = 200 } }
    eq(by.sign_in.hint, SelfTest.HINTS.not_storyteller)
    by = setup{ user = { ok = false, kind = 'http_error', status = 404 } }
    eq(by.sign_in.hint, SelfTest.HINTS.not_storyteller)
    by = setup{ user = { ok = false, kind = 'permission_denied', status = 403 } }
    eq(by.sign_in.hint, SelfTest.HINTS.link_denied)
end)

test('a check that throws becomes a failed row, not a crash', function()
    local t = SelfTest:new{ config = { get = function() error('boom') end }, network = {
        isWifiOn = function() return true end, isConnected = function() return true end } }
    local rows = t:run()
    eq(#rows, 5)
    eq(rows[2].result, 'fail')
    has(rows[2].detail, 'boom')
end)

test('the screen text names the step and what to try', function()
    local _, rows = setup{ answers = { [SERVER] = REFUSED, [LOCAL] = REFUSED } }
    local text = SelfTest.formatScreen(rows)
    has(text, 'Stopped at: Storyteller server.')
    has(text, 'FAIL · Storyteller server')
    has(text, 'Try: ' .. SelfTest.HINTS.refused)
    has(text, '2 pass, 0 warning, 2 fail, 1 skipped')
end)

test('the report has the rows and addresses but never the token', function()
    local _, rows = setup()
    local report = SelfTest.formatReport(rows, { plugin_version = '1.3.0', device = 'Kindle', server_url = SERVER })
    has(report, '[PASS] Wi-Fi: Connected to Maple House')
    has(report, 'Storyteller server: ' .. SERVER)
    has(report, 'Local server: ' .. LOCAL)
    has(report, 'Summary: 5 pass, 0 warning, 0 fail, 0 skipped')
    assert(not report:find('secret-token', 1, true), 'report holds the token')
end)

print(count .. ' tests passed')
