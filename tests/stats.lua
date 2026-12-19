-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reading time tests. Plain Lua 5.1 or LuaJIT, no KOReader needed:
--   lua tests/stats.lua
-- KOReader's network manager and the plugin's config, API and sync are
-- replaced with small fakes. The fake server keys sessions by id the way
-- Storyteller's docs/reading-stats-sync.md says.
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

local network = { connected = true, isConnected = function(self) return self.connected end }
package.loaded['ui/network/manager'] = network

local Stats = require('st_stats')

local T0 = 1797330000 -- 2026-12-15T10:20:00Z

-- Model ------------------------------------------------------------------------

test('page turns add the time between them, capped per page', function()
    local s = Stats.newSession('book', 'ebook', T0, 0.1, 'id-1')
    assert(Stats.turn(s, T0 + 40, 0.11))
    assert(Stats.turn(s, T0 + 100, 0.12))
    -- Five minutes on one page counts as the cap
    assert(Stats.turn(s, T0 + 400, 0.13))
    eq(s.seconds, 40 + 60 + Stats.MAX_PAGE_SECONDS)
    eq(s.pages, 3)
    eq(s.end_progression, 0.13)
end)

test('a long pause ends the session', function()
    local s = Stats.newSession('book', 'ebook', T0, 0.1, 'id-1')
    eq(Stats.turn(s, T0 + Stats.SESSION_BREAK_SECONDS + 1, 0.2), false)
    eq(s.seconds, 0)
end)

test('finishing counts the last page and builds what the server takes', function()
    local s = Stats.newSession('book', 'readaloud', T0, 0.1, 'id-1')
    Stats.turn(s, T0 + 60, 0.2)
    local doc = Stats.finish(s, T0 + 90, { id = 'urn:uuid:dev', name = 'KOReader' })
    eq(doc.uuid, 'id-1')
    eq(doc.kind, 'read')
    eq(doc.format, 'readaloud')
    eq(doc.seconds, 90)
    eq(doc.started, '2026-12-15T10:20:00.000Z')
    eq(doc.ended, '2026-12-15T10:21:30.000Z')
    eq(doc.startProgression, 0.1)
    eq(doc.endProgression, 0.2)
    eq(doc.pages, 1)
    eq(doc.device.name, 'KOReader')
    eq(type(doc.utcOffset), 'number')
end)

test('finishing after the book sat open caps the last page', function()
    local s = Stats.newSession('book', 'ebook', T0, 0, 'id-1')
    Stats.turn(s, T0 + 60, 0.1)
    local doc = Stats.finish(s, T0 + 3000, {})
    -- Past the session break, the last page adds nothing
    eq(doc.seconds, 60)
    eq(doc.ended, '2026-12-15T10:21:00.000Z')
end)

test('very short sessions are dropped', function()
    local s = Stats.newSession('book', 'ebook', T0, 0, 'id-1')
    eq(Stats.finish(s, T0 + 10, {}), nil)
end)

test('only ebook and readaloud are reading formats', function()
    eq(Stats.newSession('b', 'audiobook', T0, 0).format, 'ebook')
    eq(Stats.newSession('b', nil, T0, 0).format, 'ebook')
end)

test('the UTC offset is whole minutes', function()
    local offset = Stats.utcOffset(T0)
    eq(offset, math.floor(offset))
    assert(offset >= -840 and offset <= 840)
end)

test('the outbox keeps the newest sessions past its cap', function()
    local outbox = {}
    for i = 1, Stats.MAX_OUTBOX + 5 do Stats.enqueue(outbox, { uuid = tostring(i) }) end
    eq(#outbox, Stats.MAX_OUTBOX)
    eq(outbox[1].uuid, '6')
end)

test('answered sessions leave the outbox, unanswered ones stay', function()
    local outbox = { { uuid = 'a' }, { uuid = 'b' }, { uuid = 'c' }, { uuid = 'd' } }
    local batch = { outbox[1], outbox[2], outbox[3] }
    local kept, accepted, rejected = Stats.applyResults(outbox, batch, {
        { uuid = 'a', status = 'created' },
        { uuid = 'b', status = 'rejected', error = 'no book' },
        { uuid = 'c' },
    })
    eq(accepted, 1)
    eq(rejected, 1)
    eq(#kept, 2)
    eq(kept[1].uuid, 'c')
    eq(kept[2].uuid, 'd')
end)

-- Plugin side with fakes ---------------------------------------------------

local function fakePlugin(options)
    options = options or {}
    local server = { sessions = {}, puts = 0, stats = options.stats ~= false }
    local data = { server_url = 'http://server', stats_enabled = options.enabled }
    local page, pages = 1, 100
    local plugin = {
        config = {
            isLoggedIn = function() return true end,
            get = function(_, key, default)
                if data[key] == nil then return default end
                return data[key]
            end,
            set = function(_, key, value) data[key] = value end,
        },
        log = { warn = function() end, info = function() end },
        ui = {
            document = {
                getCurrentPage = function() return page end,
                getPageCount = function() return pages end,
            },
        },
        sync = {
            validateSidecar = function()
                if options.notStoryteller then return nil end
                return { book_uuid = 'book-1', format = 'ebook' }
            end,
        },
        annotations = { device = function() return { id = 'urn:uuid:dev', name = 'KOReader (Kindle)' } end },
        api = {
            getCapabilities = function()
                return { ok = true, data = server.stats and { stats = { version = 1 } } or {} }
            end,
            putReadingSessions = function(_, batch)
                server.puts = server.puts + 1
                if options.offline then return { ok = false, kind = 'timeout' } end
                local results = {}
                for i, doc in ipairs(batch) do
                    local old = server.sessions[doc.uuid]
                    server.sessions[doc.uuid] = doc
                    results[i] = { uuid = doc.uuid, status = old and 'unchanged' or 'created' }
                end
                return { ok = true, data = { results = results } }
            end,
            run = function(_, fn, opts)
                fn()
                if opts and opts.finished then opts.finished() end
                return true
            end,
        },
        isDocumentOpen = function() return true end,
    }
    local stats = Stats:new(plugin)
    local now = T0
    stats.clock = function() return now end
    return {
        stats = stats,
        server = server,
        data = data,
        advance = function(seconds) now = now + seconds end,
        turnPage = function()
            page = page + 1
            stats:onPageUpdate()
        end,
    }
end

test('a reading session goes to the server when the book closes', function()
    local f = fakePlugin()
    f.stats:onReaderReady()
    for _ = 1, 5 do
        f.advance(30)
        f.turnPage()
    end
    f.advance(20)
    f.stats:onCloseDocument()
    local sent
    for _, doc in pairs(f.server.sessions) do sent = doc end
    assert(sent, 'nothing sent')
    eq(sent.book, 'book-1')
    eq(sent.seconds, 170)
    eq(sent.pages, 5)
    eq(sent.device.name, 'KOReader (Kindle)')
    eq(#f.stats:outbox(), 0)
end)

test('sessions wait in the outbox while offline', function()
    local f = fakePlugin({ offline = true })
    f.stats:onReaderReady()
    f.advance(60)
    f.turnPage()
    f.stats:onSuspend()
    eq(#f.stats:outbox(), 1)
    f.stats:onNetworkConnected()
    eq(#f.stats:outbox(), 1)
end)

test('a long pause splits the reading into two sessions', function()
    local f = fakePlugin({ offline = true })
    f.stats:onReaderReady()
    f.advance(60)
    f.turnPage()
    f.advance(Stats.SESSION_BREAK_SECONDS + 60)
    f.turnPage()
    f.advance(60)
    f.turnPage()
    f.stats:onSuspend()
    local outbox = f.stats:outbox()
    eq(#outbox, 2)
    eq(outbox[1].seconds, 60)
    eq(outbox[2].seconds, 60)
end)

test('a server without stats gets nothing', function()
    local f = fakePlugin({ stats = false })
    f.stats:onReaderReady()
    f.advance(60)
    f.turnPage()
    f.stats:onCloseDocument()
    eq(f.server.puts, 0)
    eq(#f.stats:outbox(), 1)
end)

test('books from elsewhere are not measured', function()
    local f = fakePlugin({ notStoryteller = true })
    f.stats:onReaderReady()
    f.advance(60)
    f.turnPage()
    f.stats:onCloseDocument()
    eq(#f.stats:outbox(), 0)
end)

test('turning it off stops measuring', function()
    local f = fakePlugin({ enabled = false })
    f.stats:onReaderReady()
    f.advance(60)
    f.turnPage()
    f.stats:onCloseDocument()
    eq(#f.stats:outbox(), 0)
end)

print(string.format('%d tests passed', count))
