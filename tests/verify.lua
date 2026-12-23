-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Book verification retry tests. LuaJIT (it yields across pcall, as KOReader
-- does), no KOReader needed:
--   luajit tests/verify.lua
-- KOReader's UI, network manager and the plugin's sidecar and server are
-- replaced with small fakes. The real st_async coroutine runner is used, with
-- a fake scheduler that runs timers in order and records their delays.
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

-- Fakes ------------------------------------------------------------------------

local timers, delays, shown = {}, {}, {}
local UI = {
    show = function(_, widget) shown[#shown + 1] = widget.text end,
    close = function() end,
    forceRePaint = function() end,
    scheduleIn = function(_, delay, fn)
        timers[#timers + 1] = fn
        delays[#delays + 1] = delay
    end,
    unschedule = function() end,
    nextTick = function(_, fn) timers[#timers + 1] = fn end,
    preventStandby = function() end,
    allowStandby = function() end,
}
local function runTimers()
    while #timers > 0 do table.remove(timers, 1)() end
end
local Widget = {}
function Widget:new(o) return setmetatable(o or {}, { __index = self }) end

package.loaded['ui/uimanager'] = UI
package.loaded['ui/widget/infomessage'] = Widget
package.loaded['ui/widget/buttondialog'] = Widget
package.loaded['ui/network/manager'] = { isConnected = function() return true end }
package.loaded['ui/event'] = { new = function() return {} end }
package.loaded['gettext'] = function(s) return s end
package.loaded['socket'] = { gettime = os.time }
package.loaded['ffi/util'] = {}
package.loaded['rapidjson'] = {}
package.loaded['logger'] = { warn = function() end }
package.loaded['st_locator'] = {}
package.loaded['st_epub'] = {}

-- Each call answers with the next scripted reason, then "ok".
local sidecar_answers = {}
package.loaded['st_sidecar'] = {
    verifyAsset = function()
        local answer = table.remove(sidecar_answers, 1)
        if not answer then return true, 'ok' end
        return false, answer.reason, answer.detail
    end,
}

local Async = require('st_async')
local Sync = require('st_sync')

local function fixture(book_answers)
    local logs = {}
    local api = { calls = 0 }
    function api:getBook()
        self.calls = self.calls + 1
        return table.remove(book_answers, 1) or { ok = true, kind = 'success', data = {} }
    end
    local plugin = {
        api = api,
        ui = { document = { file = '/books/geb.epub' } },
        log = {
            info = function(_, name, data) logs[#logs + 1] = { 'info', name, data } end,
            warn = function(_, name, data) logs[#logs + 1] = { 'warn', name, data } end,
            error = function() end,
        },
    }
    local sync = setmetatable({ plugin = plugin }, { __index = Sync })
    return sync, api, logs
end

local function inTask(fn)
    local owner = {}
    local result = {}
    assert(Async:run(owner, 'verify', nil, function() result = { fn() } end))
    runTimers()
    return result
end

local sidecar = { book_uuid = 'geb', format = 'readaloud' }

local function reset()
    timers, delays, shown, sidecar_answers = {}, {}, {}, {}
end

-- Tests ------------------------------------------------------------------------

test('a dropped connection on the first try is retried and the push goes on', function()
    reset()
    local sync, api = fixture({ { ok = false, kind = 'network_error', status_line = 'host not found' } })
    local result = inTask(function() return sync:verifyAsset(sidecar, false) end)
    eq(result[1], true, 'verified')
    eq(result[2], 'ok', 'kind')
    eq(api.calls, 2, 'book lookups')
    eq(delays[1], 2, 'first wait')
    eq(#shown, 0, 'messages shown')
end)

test('a file probe that fails once is retried', function()
    reset()
    sidecar_answers = { { reason = 'transient', detail = { step = 'file_hash', kind = 'http_error', status = 502 } } }
    local sync, api, logs = fixture({})
    local result = inTask(function() return sync:verifyAsset(sidecar, false) end)
    eq(result[1], true, 'verified')
    eq(api.calls, 2, 'book lookups')
    local logged
    for _, line in ipairs(logs) do
        if line[2] == 'sync_asset_verify_failed' then logged = line[3] end
    end
    assert(logged, 'probe failure was not logged')
    eq(logged.detail.step, 'file_hash', 'logged step')
    eq(logged.detail.status, 502, 'logged status')
end)

test('a failure that keeps coming back gives up after three tries', function()
    reset()
    local failing = {}
    for i = 1, 3 do failing[i] = { ok = false, kind = 'network_error' } end
    local sync, api, logs = fixture(failing)
    local result = inTask(function() return sync:verifyAsset(sidecar, false) end)
    eq(result[1], false, 'verified')
    eq(result[2], 'transient', 'kind')
    eq(api.calls, 3, 'book lookups')
    eq(delays[1], 2, 'first wait')
    eq(delays[2], 5, 'second wait')
    eq(logs[#logs][2], 'sync_book_verify_give_up', 'last log line')
end)

test('timeouts, missing books and auth failures are not retried', function()
    for _, case in ipairs({
        { { ok = false, kind = 'timeout' }, 'timeout' },
        { { ok = false, kind = 'handled_error', status = 404 }, 'stale' },
        { { ok = false, kind = 'not_authenticated' }, 'auth' },
    }) do
        reset()
        local sync, api = fixture({ case[1] })
        local result = inTask(function() return sync:verifyAsset(sidecar, true) end)
        eq(result[2], case[2], 'kind')
        eq(api.calls, 1, case[2] .. ' lookups')
        eq(#delays, 0, case[2] .. ' waits')
    end
end)

test('outside a background task there is no wait and no retry', function()
    reset()
    local sync, api = fixture({ { ok = false, kind = 'network_error' } })
    local ok, kind = sync:verifyAsset(sidecar, true)
    eq(ok, false, 'verified')
    eq(kind, 'transient', 'kind')
    eq(api.calls, 1, 'book lookups')
end)

test('closing the book during the wait stops the retry', function()
    reset()
    local sync, api = fixture({})
    function api:getBook()
        self.calls = self.calls + 1
        sync.plugin.ui.document.file = '/books/other.epub'
        return { ok = false, kind = 'network_error' }
    end
    local result = inTask(function() return sync:verifyAsset(sidecar, true) end)
    eq(result[1], false, 'verified')
    eq(result[2], 'transient', 'kind')
    eq(api.calls, 1, 'book lookups')
end)

test('a task cancelled while it waits does not resume its work', function()
    reset()
    local owner = {}
    local after_sleep = false
    assert(Async:run(owner, 'sleepy', nil, function()
        Async:sleep(2)
        after_sleep = true
    end))
    Async:cancel(owner, 'sleepy')
    runTimers()
    eq(after_sleep, false, 'resumed after cancel')
    eq(Async:isBusy(), false, 'task still registered')
end)

-- The question about two places ---------------------------------------------------

package.loaded['st_sidecar'].validate = function() return true, { book_uuid = 'geb', format = 'ebook' } end

local NOW_MS = os.time() * 1000
local function place(total, title, timestamp)
    return { timestamp = timestamp, locator = { href = 'ch.xhtml', type = 'application/xhtml+xml', title = title,
        locations = { totalProgression = total } } }
end
local function questionFixture(page, remote, device, modified)
    reset()
    local sync, api = fixture({})
    local applied = {}
    function api:getPosition() return { ok = true, data = remote } end
    function api:getProgress(book_uuid, format)
        self.asked = book_uuid .. ' ' .. format
        if not device then return { ok = false, kind = 'handled_error', status = 404 } end
        return { ok = true, data = { device = { name = device },
            modified = os.date('!%Y-%m-%dT%H:%M:%S.123Z', math.floor((modified or remote.timestamp) / 1000)) } }
    end
    sync.active, sync.filepath, sync.sidecar = true, '/books/geb.epub', { book_uuid = 'geb', format = 'ebook' }
    sync.plugin.ui.document.getCurrentPage = function() return page end
    sync.plugin.ui.toc = { getTocTitleOfCurrentPage = function() return 'The Harbor' end }
    function sync:buildPayload() return place(0.124, nil, NOW_MS) end
    function sync:applyRemote(data) applied[#applied + 1] = data; return true, true end
    UI.show = function(_, widget) shown[#shown + 1] = widget.text or widget.title end
    inTask(function() return sync:fetchRemoteIfNewer(true, 'open') end)
    return applied, api
end

test('the question names the device, the chapters and when the place was saved', function()
    local applied, api = questionFixture(12, place(0.43, 'Paper Boats', NOW_MS), 'Pixel 9 (Storyteller)')
    eq(#applied, 0, 'places applied unasked')
    eq(api.asked, 'geb ebook', 'progress asked for')
    eq(shown[1], 'Go to your place from Pixel 9?\n\nThere: 43%, Paper Boats\nSaved ' ..
        os.date('today at %H:%M', NOW_MS / 1000) .. '\n\nHere: 12%, The Harbor')
end)

test('the question does without a device or chapter the server can not give', function()
    questionFixture(12, place(0.43, nil, NOW_MS), nil)
    assert(shown[1]:find('^Go to your place from another device%?\n\nThere: 43%%\nSaved today'), shown[1])
    -- The server got another place between the two answers: not that device's.
    questionFixture(12, place(0.43, nil, NOW_MS), 'Pixel 9', NOW_MS - 60000)
    assert(shown[1]:find('^Go to your place from another device%?'), shown[1])
end)

test('a book opened for the first time goes to the other place without asking', function()
    local remote = place(0.43, 'Paper Boats', NOW_MS)
    local applied = questionFixture(1, remote, 'Pixel 9')
    eq(applied[1], remote, 'applied place')
    eq(#shown, 0, 'questions')
end)

test('times read like a person says them', function()
    local Models = require('st_models')
    local now = os.time{ year = 2026, month = 3, day = 1, hour = 8, min = 0 }
    local function at(year, month, day) return os.time{ year = year, month = month, day = day, hour = 21, min = 5 } * 1000 end
    eq(Models.formatTimestamp(at(2026, 3, 1), now), 'today at 21:05')
    eq(Models.formatTimestamp(at(2026, 2, 28), now), 'yesterday at 21:05')
    eq(Models.formatTimestamp(at(2026, 1, 9), now), 'Jan 09 at 21:05')
    eq(Models.formatTimestamp(at(2025, 12, 31), now), 'Dec 31, 2025 at 21:05')
    eq(Models.formatTimestamp(nil, now), nil)
end)

test('the file hash probe waits longer than an ordinary API call', function()
    local Api = require('st_api')
    local seen
    local api = Api:new({ request = function(_, args) seen = args; return { ok = true } end })
    api:getFileHash('geb', 'readaloud')
    assert(seen.probe_hash, 'not a probe')
    eq(seen.timeout_block, 60, 'block timeout')
    eq(seen.timeout_total, 90, 'total timeout')
    api:getBook('geb')
    eq(seen.timeout_block, nil, 'book lookup block timeout')
end)

print('1..' .. count)
