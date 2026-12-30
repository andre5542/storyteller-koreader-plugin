-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reading position sync tests: what happens when the server saves a place but
-- its reply is lost. Plain Lua 5.1 or LuaJIT, no KOReader needed:
--   lua tests/sync.lua
-- KOReader, the sidecar file and the server are small fakes. The fake server
-- follows Storyteller's rule: an older place is refused with a 409.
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

local widget = { new = function(_, o) return o end }
package.loaded['ui/widget/buttondialog'] = widget
package.loaded['ui/widget/infomessage'] = widget
package.loaded['ui/network/manager'] = { isConnected = function() return true end }
package.loaded['ui/uimanager'] = {
    show = function() end, close = function() end, nextTick = function() end,
    scheduleIn = function() end, unschedule = function() end,
}
package.loaded['socket'] = { gettime = os.time }
package.loaded['gettext'] = function(text) return text end
package.loaded['st_async'] = { cancel = function() end, current = function() return true end }

local files = {}
package.loaded['st_sidecar'] = {
    validate = function(_, filepath) return files[filepath] ~= nil, files[filepath] end,
    read = function(_, filepath) return files[filepath] end,
    verifyAsset = function() return true end,
    updateSyncFields = function(_, filepath, timestamp, _, _, pending)
        files[filepath].last_sync_timestamp = timestamp
        files[filepath].pending_position = pending
        return true
    end,
    setPendingPosition = function(_, filepath, payload)
        files[filepath].pending_position = payload
        return true
    end,
}
local function place(progression)
    return {
        href = 'ch.xhtml', type = 'application/xhtml+xml',
        locations = { totalProgression = progression },
    }
end
local here
package.loaded['st_locator'] = {
    build = function(_, _, _, timestamp) return { locator = place(here), timestamp = timestamp } end,
}

local Models = require('st_models')
local clock = 1000000
Models.nowMs = function() clock = clock + 60000; return clock end
local Sync = require('st_sync')

local function setup()
    local file = '/books/a.epub'
    files = { [file] = { book_uuid = 'a', last_sync_timestamp = clock } }
    here = 0.2
    local server = { place = { locator = place(0.2), timestamp = clock }, lose_reply = false, saves = 0 }
    local api = {}
    function api.getBook() return { ok = true, data = {} } end
    function api.getPosition() return { ok = true, data = server.place } end
    function api.savePosition(_, _, locator, timestamp)
        if timestamp < server.place.timestamp then
            return { ok = false, kind = 'handled_error', status = 409 }
        end
        server.place = { locator = locator, timestamp = timestamp }
        server.saves = server.saves + 1
        if server.lose_reply then return { ok = false, kind = 'timeout' } end
        return { ok = true }
    end
    local log = { info = function() end, warn = function() end }
    local config = {
        get = function(_, key) return key == 'sync_enabled' or key == 'server_url' end,
        isLoggedIn = function() return true end,
    }
    local ui = { document = { file = file } }
    local function open()
        local sync = Sync:new({ api = api, log = log, config = config, ui = ui })
        sync.verifyAsset = function() return true end
        sync.asked = 0
        sync.showConflict = function(self) self.asked = self.asked + 1 end
        sync:startAuto()
        return sync
    end
    return server, open, file
end

local function read(sync, progression)
    here = progression
    sync:markPendingProgress()
end

test('a retry after a lost reply does not ask about the same place', function()
    local server, open = setup()
    local sync = open()
    server.lose_reply = true
    read(sync, 0.3)
    eq(sync:pushProgressIfPossible('debounce'), false)
    server.lose_reply = false
    eq(sync:pushProgressIfPossible('debounce'), true)
    eq(sync.asked, 0, 'questions')
    eq(sync:hasPendingProgress(), false)
end)

test('reading on after a lost reply sends the new place', function()
    local server, open = setup()
    local sync = open()
    server.lose_reply = true
    read(sync, 0.3)
    sync:pushProgressIfPossible('debounce')
    read(sync, 0.4)
    sync:pushProgressIfPossible('debounce')
    server.lose_reply = false
    read(sync, 0.5)
    eq(sync:pushProgressIfPossible('debounce'), true)
    eq(sync.asked, 0, 'questions')
    eq(server.place.locator.locations.totalProgression, 0.5)
end)

test('closing and opening the book keeps which places were sent', function()
    local server, open, file = setup()
    local sync = open()
    server.lose_reply = true
    read(sync, 0.3)
    sync:pushProgressIfPossible('debounce')
    server.lose_reply = false
    read(sync, 0.4)
    sync:stopAuto(false)
    eq(files[file].pending_position.locator.locations.totalProgression, 0.4)
    sync = open()
    eq(sync:pushProgressIfPossible('debounce'), true)
    eq(sync.asked, 0, 'questions')
    eq(files[file].pending_position, nil)
end)

test('a closed book whose place arrived is not left waiting', function()
    local server, open, file = setup()
    local sync = open()
    server.lose_reply = true
    read(sync, 0.3)
    sync:pushProgressIfPossible('debounce')
    sync:stopAuto(false)
    server.lose_reply = false
    eq(sync:sendSavedPlace(file, 'waiting'), true)
    eq(files[file].pending_position, nil)
    eq(files[file].last_sync_timestamp, server.place.timestamp)
end)

test('a place from another device still asks', function()
    local server, open = setup()
    local sync = open()
    server.lose_reply = true
    read(sync, 0.3)
    sync:pushProgressIfPossible('debounce')
    server.lose_reply = false
    server.place = { locator = place(0.8), timestamp = Models.nowMs() }
    read(sync, 0.4)
    eq(sync:pushProgressIfPossible('debounce'), false)
    eq(sync.asked, 1, 'questions')
    eq(server.place.locator.locations.totalProgression, 0.8)
end)

print(count .. ' tests passed')
