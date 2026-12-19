-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Highlight/bookmark sync tests. Plain Lua 5.1 or LuaJIT, no KOReader needed:
--   lua tests/annotations.lua
-- KOReader's UI and the plugin's EPUB helpers are replaced with small fakes,
-- and a fake server follows the rules in Storyteller's docs/annotation-sync.md
-- (deletion wins, newer edit wins, revision cursor).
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

-- Fakes for KOReader modules -------------------------------------------------
local scheduled = {}
package.loaded['ui/event'] = { new = function(_, name, args) return { name = name, args = args } end }
package.loaded['ui/widget/infomessage'] = { new = function(_, o) return o end }
local network = { connected = true, isConnected = function(self) return self.connected end }
package.loaded['ui/network/manager'] = network
local shown = {}
package.loaded['ui/uimanager'] = {
    show = function(_, w) shown[#shown + 1] = w.text end,
    scheduleIn = function(_, _, fn) scheduled[fn] = true end,
    unschedule = function(_, fn) scheduled[fn] = nil end,
    setDirty = function() end,
}
package.loaded['st_async'] = { cancel = function() end }
package.loaded['st_epub'] = {
    xpointerToLocator = function(_, _, xp)
        local n = tonumber(xp:match('DocFragment%[(%d+)%]'))
        return { href = 'OEBPS/ch' .. tostring((n or 1) - 1) .. '.xhtml' }
    end,
    totalProgressionToXPointer = function(_, _, p)
        return string.format('/body/DocFragment[%d]/body/p[1]/text().0', 2 + math.floor(p * 4))
    end,
}

local Model = require('st_annotation_model')
local Annotations = require('st_annotations')

-- Model ------------------------------------------------------------------------

test('ISO times convert without the device time zone', function()
    eq(Model.isoToEpoch('1970-01-01T00:00:00Z'), 0)
    eq(Model.isoToEpoch('2026-12-15T10:20:30.123Z'), 1797330030)
    eq(Model.isoToEpoch('2026-12-15T05:20:30-05:00'), 1797330030)
    eq(Model.epochToIso(1797330030), '2026-12-15T10:20:30.000Z')
    eq(Model.isoToEpoch('garbage'), nil)
    -- Local round trip, whatever zone the test machine is in.
    eq(Model.isoToLocal(Model.localToIso('2026-03-08 02:30:00')) ~= nil, true)
    eq(Model.localToIso(Model.isoToLocal('2026-12-15T10:20:30Z')), '2026-12-15T10:20:30.000Z')
end)

test('UUIDs are version 4 and differ', function()
    local a, b = Model.newUuid(), Model.newUuid()
    assert(a:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x+$'), a)
    assert(a ~= b)
    eq(Model.newUuid(string.rep('\255', 16)), 'ffffffff-ffff-4fff-bfff-ffffffffffff')
end)

test('kinds and syncable items', function()
    eq(Model.itemKind({ drawer = 'lighten', pos0 = 'a', pos1 = 'b' }), 'highlight')
    eq(Model.itemKind({ drawer = 'lighten', pos0 = 'a', pos1 = 'b', note = 'n' }), 'note')
    eq(Model.itemKind({ page = '/body/x' }), 'bookmark')
    eq(Model.isSyncable({ datetime = 'd', page = 3 }), false) -- PDF page numbers
    eq(Model.isSyncable({ datetime = 'd', pos0 = {}, pos1 = {} }), false)
    eq(Model.isSyncable({ datetime = 'd', page = '/body/x' }), true)
end)

test('refresh assigns UUIDs, notices edits and deletions', function()
    local state = Model.loadState(nil, 'book', 'srv', 'u')
    local items = {
        { datetime = '2026-12-01 10:00:00', drawer = 'lighten', color = 'yellow', text = 'Call me',
          pos0 = '/p0', pos1 = '/p1', page = '/p0' },
        { datetime = '2026-12-01 10:05:00', page = '/b' },
    }
    local n = 0
    local function uuid() n = n + 1; return 'u' .. n end
    eq(Model.refresh(state, items, 'NOW', uuid), 2)
    for _, e in pairs(state.entries) do e.synced = true end
    eq(Model.refresh(state, items, 'NOW', uuid), 0)
    items[1].note = 'hi'
    eq(Model.refresh(state, items, 'LATER', uuid), 1)
    eq(state.entries.u1.kind, 'note')
    eq(state.entries.u1.modified, 'LATER')
    table.remove(items, 2)
    eq(Model.refresh(state, items, 'LATEST', uuid), 2)
    eq(state.entries.u2.deleted, 'LATEST')
    eq(n, 2)
end)

test('a state for another server sends everything again', function()
    local state = Model.loadState(nil, 'book', 'srv', 'u')
    state.entries.x = { key = 'k', synced = true }
    state.cursor = '9'
    local moved = Model.loadState(state, 'book', 'other', 'u')
    eq(moved.entries.x.synced, false)
    eq(moved.cursor, '0')
    eq(Model.loadState({ version = 99 }, 'b', 's', 'u').cursor, '0')
end)

test('results only clear what was sent unchanged', function()
    local state = Model.loadState(nil, 'book', 'srv', 'u')
    state.entries.a = { key = 'a', sig = 's1', synced = false }
    state.entries.b = { key = 'b', sig = 's1', synced = false }
    state.entries.c = { key = 'c', deleted = 'T', synced = false }
    state.entries.d = { key = 'd', sig = 's1', synced = false }
    local sent = { a = 's1', b = 's1', c = 'T', d = 's1' }
    state.entries.b.sig = 's2' -- edited while the request ran
    local ok, rejected = Model.applyResults(state, sent, {
        { uuid = 'a', status = 'created' }, { uuid = 'b', status = 'updated' },
        { uuid = 'c', status = 'deleted' }, { uuid = 'd', status = 'rejected' },
    })
    eq(ok, 2); eq(rejected, 1)
    eq(state.entries.a.synced, true)
    eq(state.entries.b.synced, false)
    eq(state.entries.c, nil)
    eq(state.entries.d.synced, true)
end)

test('crengine references and local fields', function()
    eq(Model.crengineFrom({ 'a.xhtml#char=4', 'a.xhtml#crengine(/body/DocFragment[3]/body/p/text().0)' }),
        '/body/DocFragment[3]/body/p/text().0')
    eq(Model.crengineFrom({ 'a.xhtml#/body/DocFragment[2]/body' }), '/body/DocFragment[2]/body')
    eq(Model.crengineFrom({ 'a.xhtml#epubcfi(/6/4)' }), nil)
    local f = Model.localFields({ kind = 'highlight', style = 'wavy', color = 'Blue', quote = 'q', note = '' })
    eq(f.drawer, 'lighten'); eq(f.color, 'blue'); eq(f.text, 'q'); eq(f.note, nil)
    eq(Model.localFields({ kind = 'highlight', color = '#ff0' }).color, nil)
    eq(Model.localFields({ kind = 'bookmark', color = 'red' }).color, nil)
end)

-- Fake server ------------------------------------------------------------------

-- A clock that moves one second per reading, so edit order is clear.
local tick = 0
Model.nowIso = function()
    tick = tick + 1
    return Model.epochToIso(1800000000 + tick)
end

local function copy(t)
    if type(t) ~= 'table' then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = copy(v) end
    return c
end

local function Server()
    local server = { rows = {}, revision = 0, requests = 0, supported = true }
    function server:put(list)
        self.requests = self.requests + 1
        local results = {}
        for _, a in ipairs(list) do
            assert(a.device and a.device.id:match('^urn:uuid:'), 'device id')
            assert(a.created and a.modified and a.kind and a.format, 'required fields')
            local old = self.rows[a.uuid]
            local status
            if not old then
                status = a.deleted and 'deleted' or 'created'
            elseif old.deleted then
                status = 'unchanged'
            elseif a.deleted then
                status = 'deleted'
            elseif a.modified > old.modified then
                status = 'updated'
            else
                status = 'unchanged'
            end
            if status ~= 'unchanged' then
                local row = copy(a)
                if old and not a.deleted then row.created = old.created end
                if row.references and not row.deleted then
                    row.locations = { [row.format] = copy(row.references) }
                end
                self.revision = self.revision + 1
                row.revision = self.revision
                self.rows[a.uuid] = row
            end
            results[#results + 1] = { uuid = a.uuid, status = status }
        end
        return { ok = true, data = { results = results } }
    end
    function server:changes(book, since, limit)
        self.requests = self.requests + 1
        local list = {}
        for _, row in pairs(self.rows) do
            if row.book == book and row.revision > tonumber(since) then list[#list + 1] = copy(row) end
        end
        table.sort(list, function(a, b) return a.revision < b.revision end)
        local page = {}
        for i = 1, math.min(limit, #list) do page[i] = list[i] end
        local cursor = #page > 0 and tostring(page[#page].revision) or since
        return { ok = true, data = { annotations = page, cursor = cursor, more = #list > limit } }
    end
    return server
end

-- Fake KOReader reader ---------------------------------------------------------

local function Device(server, name, opts)
    opts = opts or {}
    local settings = {}
    local events = {}
    local annotation = { annotations = {} }
    function annotation:addItem(item)
        item.datetime = '2030-01-01 00:00:00'
        table.insert(self.annotations, item)
        return #self.annotations
    end
    local document = {
        file = '/books/' .. name .. '.epub',
        info = {},
        isXPointerInDocument = function(_, xp) return not (opts.missing and xp:find(opts.missing, 1, true)) end,
        getPageFromXPointer = function() return 26 end,
        getPageCount = function() return 100 end,
    }
    local ui = {
        document = document,
        annotation = annotation,
        dialog = {},
        doc_settings = {
            readSetting = function(_, k) return settings[k] end,
            saveSetting = function(_, k, v) settings[k] = v end,
        },
        handleEvent = function(_, e) events[#events + 1] = e end,
    }
    local config = { data = { server_url = 'http://srv', user_id = 'user' } }
    function config:get(k, d) local v = self.data[k]; if v == nil then return d end; return v end
    function config:set(k, v) self.data[k] = v end
    function config:isLoggedIn() return true end
    local plugin = {
        ui = ui,
        config = config,
        log = { info = function() end, warn = function(_, ...) events[#events + 1] = { warn = ... } end },
        sync = {
            suspended = false,
            documentFile = function() return document.file end,
            validateSidecar = function() return { book_uuid = 'book-1', format = opts.format or 'ebook' } end,
        },
        api = {
            run = function(_, fn, options)
                fn()
                if options and options.finished then options.finished(true, false) end
                return true
            end,
            whenConnected = function(self, fn, options) return self:run(fn, options) end,
            getCapabilities = function()
                return { ok = true, data = server.supported and { annotations = { version = 1 } } or {} }
            end,
            putAnnotations = function(_, list) return server:put(list) end,
            getAnnotationChanges = function(_, book, since, limit) return server:changes(book, since, limit) end,
        },
    }
    local sync = Annotations:new(plugin)
    sync:onReaderReady()
    return {
        sync = sync, ui = ui, list = annotation.annotations, settings = settings,
        events = events, plugin = plugin,
    }
end

local function highlight(datetime, chapter, text, note)
    local p0 = string.format('/body/DocFragment[%d]/body/p[2]/text().0', chapter + 1)
    return {
        datetime = datetime, drawer = 'lighten', color = 'yellow', text = text, note = note,
        chapter = 'Chapter ' .. chapter, pos0 = p0, pos1 = p0:gsub('%.0$', '.10'), page = p0,
    }
end

test('a highlight made on one device appears on another, and edits follow', function()
    local server = Server()
    local a, b = Device(server, 'a'), Device(server, 'b')
    a.list[1] = highlight('2026-12-15 09:00:00', 2, 'Call me Ishmael.')
    a.list[2] = { datetime = '2026-12-15 09:01:00', page = '/body/DocFragment[4]/body/p[1]/text().0', chapter = 'Four',
                  text = 'in Four' }
    a.sync:sync(false)
    local sent = 0
    for _, row in pairs(server.rows) do
        sent = sent + 1
        eq(row.book, 'book-1')
        eq(row.device.name, 'KOReader')
        if row.kind == 'highlight' then
            eq(row.references.start[1], 'OEBPS/ch2.xhtml#crengine(/body/DocFragment[3]/body/p[2]/text().0)')
            eq(row.references['end'][1], 'OEBPS/ch2.xhtml#crengine(/body/DocFragment[3]/body/p[2]/text().10)')
            eq(row.quote, 'Call me Ishmael.')
            eq(row.style, 'lighten')
            eq(row.progression, 0.25)
        else
            eq(row.kind, 'bookmark')
            eq(row.references['end'], nil)
            -- KOReader's label for a bookmark is not a quote from the book.
            eq(row.quote, nil)
        end
    end
    eq(sent, 2)
    -- The echo of a's own items changes nothing on a.
    eq(#a.list, 2)

    b.sync:sync(false)
    eq(#b.list, 2)
    local h
    for _, item in ipairs(b.list) do if item.drawer then h = item end end
    eq(h.text, 'Call me Ishmael.')
    eq(h.pos0, '/body/DocFragment[3]/body/p[2]/text().0')
    eq(h.datetime, Model.isoToLocal(Model.localToIso('2026-12-15 09:00:00')))
    -- Syncing again changes nothing and sends nothing.
    local before = server.revision
    b.sync:sync(false)
    eq(server.revision, before)
    eq(#b.list, 2)

    -- b adds a note; a gets it.
    h.note = 'First line'
    b.sync:sync(false)
    a.sync:sync(false)
    local ah
    for _, item in ipairs(a.list) do if item.drawer then ah = item end end
    eq(ah.note, 'First line')
    eq(#a.list, 2)
end)

test('a deletion on one device removes the item everywhere, and wins over edits', function()
    local server = Server()
    local a, b = Device(server, 'a'), Device(server, 'b')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'Some years ago')
    a.sync:sync(false)
    b.sync:sync(false)
    eq(#b.list, 1)
    -- a edits, b deletes, b syncs first.
    a.list[1].note = 'edit that loses'
    table.remove(b.list, 1)
    b.sync:sync(false)
    a.sync:sync(false)
    eq(#a.list, 0)
    local live = 0
    for _, row in pairs(server.rows) do if not row.deleted then live = live + 1 end end
    eq(live, 0)
    -- The tombstone is not sent again.
    local before = server.revision
    b.sync:sync(false)
    eq(server.revision, before)
end)

test('existing highlights go up the first time, and a fresh settings file sends no deletions', function()
    local server = Server()
    local a = Device(server, 'a')
    for i = 1, 3 do a.list[i] = highlight('2026-12-0' .. i .. ' 08:00:00', i, 'quote ' .. i) end
    a.sync:sync(false)
    local n = 0
    for _ in pairs(server.rows) do n = n + 1 end
    eq(n, 3)
    -- Same book, settings wiped (book removed and downloaded again).
    local again = Device(server, 'a')
    again.sync:sync(false)
    eq(#again.list, 3)
    for _, row in pairs(server.rows) do eq(row.deleted, nil) end
end)

test('a server without annotations gets one capabilities check and nothing else', function()
    local server = Server()
    server.supported = false
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'x')
    a.sync:sync(true)
    a.sync:sync(false)
    eq(server.requests, 0)
    eq(shown[#shown], "This Storyteller server doesn't sync highlights yet.")
end)

test('annotations the book cannot place are skipped and counted', function()
    local server = Server()
    local a = Device(server, 'a')
    local b = Device(server, 'b', { missing = 'DocFragment[3]' })
    a.list[1] = highlight('2026-12-15 09:00:00', 2, 'missing here')
    a.list[2] = highlight('2026-12-15 09:00:01', 3, 'present')
    a.sync:sync(false)
    b.sync:sync(true)
    eq(#b.list, 1)
    eq(b.list[1].text, 'present')
    assert(shown[#shown]:find("1 couldn't be placed"), shown[#shown])
end)

test('a readaloud copy uses the readaloud locations', function()
    local server = Server()
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 2, 'text')
    a.sync:sync(false)
    local r = Device(server, 'r', { format = 'readaloud' })
    r.sync:sync(false)
    -- The fake server only fills the sender's format, so nothing to place.
    eq(#r.list, 0)
    for _, row in pairs(server.rows) do
        row.locations.readaloud = { start = { 'x#crengine(/body/DocFragment[5]/body/p/text().0)' },
            ['end'] = { 'x#crengine(/body/DocFragment[5]/body/p/text().4)' } }
        server.revision = server.revision + 1
        row.revision = server.revision
    end
    r.sync:sync(false)
    eq(#r.list, 1)
    eq(r.list[1].pos0, '/body/DocFragment[5]/body/p/text().0')
end)

test('the newer edit wins on every device', function()
    local server = Server()
    local a, b = Device(server, 'a'), Device(server, 'b')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'q')
    a.sync:sync(false)
    b.sync:sync(false)
    -- b changes the colour on the server side; a changes the note locally
    -- but hasn't synced yet.
    b.list[1].color = 'blue'
    b.sync:sync(false)
    a.list[1].note = 'mine'
    a.sync:sync(false)
    -- a's edit is newer, so the server keeps a's whole copy (yellow with the
    -- note) and b follows.
    eq(a.list[1].note, 'mine')
    eq(a.list[1].color, 'yellow')
    b.sync:sync(false)
    eq(b.list[1].note, 'mine')
    eq(b.list[1].color, 'yellow')
end)

test('the state is saved in the book settings with the annotations', function()
    local server = Server()
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'q')
    a.sync:onSaveSettings()
    local saved = a.settings.storyteller_annotations
    assert(saved and next(saved.entries), 'state saved')
    local uuid = next(saved.entries)
    -- Close before syncing: the close-time push uses the same UUID.
    a.sync.supported['http://srv'] = true
    a.sync:onCloseDocument()
    assert(server.rows[uuid], 'sent with the saved uuid')
end)

-- Sync for all books -----------------------------------------------------------

local Library = require('st_library_annotations')

local function Settings(data)
    local s = { data = data or {}, flushed = 0 }
    function s:readSetting(k) return self.data[k] end
    function s:saveSetting(k, v) self.data[k] = v end
    function s:flush() self.flushed = self.flushed + 1 end
    return s
end

-- A device whose books are closed: their settings are tables keyed by path.
local function Shelf(server, books, open_file)
    local device = Device(server, 'shelf')
    local plugin = device.plugin
    plugin.annotations = device.sync
    plugin.sync.documentFile = function() return open_file end
    local settings = {}
    for path in pairs(books) do settings[path] = Settings(books[path].data) end
    local library = Library:new(plugin, {
        bookFiles = function()
            local list = {}
            for path in pairs(books) do list[#list + 1] = path end
            table.sort(list)
            return list
        end,
        storytellerBook = function(path) return books[path].book end,
        openSettings = function(path) return settings[path] end,
    })
    return library, settings
end

test('sync for all books brings another device\'s highlight into a closed book', function()
    local server = Server()
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'quote', 'a note')
    a.sync:sync(false)
    local library, settings = Shelf(server, {
        ['/books/one.epub'] = { book = { uuid = 'book-1', format = 'ebook' } },
    })
    local summary = library:run()
    eq(summary.kind, 'ok', 'kind')
    eq(summary.books, 1, 'books')
    eq(summary.added, 1, 'added')
    local book = settings['/books/one.epub']
    local list = book.data.annotations
    eq(#list, 1, 'items in the closed book')
    eq(list[1].text, 'quote', 'text')
    eq(list[1].note, 'a note', 'note')
    eq(list[1].pos0, a.list[1].pos0, 'placed where the server says')
    eq(book.data.annotations_externally_modified, true, 'KOReader re-sorts on open')
    assert(book.flushed > 0, 'written')
    -- A second run finds nothing new and adds no copy.
    summary = library:run()
    eq(summary.added, 0, 'nothing new')
    eq(#book.data.annotations, 1, 'no duplicate')
    -- Opening the book later doesn't add it again either: the state came along.
    local saved = book.data.storyteller_annotations
    assert(saved and next(saved.entries), 'state saved with the book')
end)

test('sync for all books removes a deleted highlight and keeps local edits', function()
    local server = Server()
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'first')
    a.list[2] = highlight('2026-12-15 09:01:00', 2, 'second')
    a.sync:sync(false)
    local library, settings = Shelf(server, {
        ['/books/one.epub'] = { book = { uuid = 'book-1', format = 'ebook' } },
    })
    library:run()
    local list = settings['/books/one.epub'].data.annotations
    eq(#list, 2, 'both arrived')
    -- Here: a note added while the book was closed elsewhere. There: the
    -- first highlight is deleted.
    for _, item in ipairs(list) do
        if item.text == 'second' then item.note = 'mine' end
    end
    table.remove(a.list, 1)
    a.sync:sync(false)
    local summary = library:run()
    eq(summary.removed, 1, 'removed')
    eq(#list, 1, 'one left')
    eq(list[1].text, 'second', 'the right one left')
    eq(list[1].note, 'mine', 'local edit kept')
end)

test('sync for all books leaves the open book, old notes and unplaced items alone', function()
    local server = Server()
    local a = Device(server, 'a')
    a.list[1] = highlight('2026-12-15 09:00:00', 1, 'q')
    a.sync:sync(false)
    -- An item the server couldn't place in a copy in another format.
    server.rows[next(server.rows)].format = 'readaloud'
    server.rows[next(server.rows)].locations = {}
    local library, settings = Shelf(server, {
        ['/books/open.epub'] = { book = { uuid = 'book-1', format = 'ebook' } },
        ['/books/old.epub'] = { book = { uuid = 'book-1', format = 'ebook' }, data = { highlight = { {} } } },
        ['/books/other.epub'] = { book = { uuid = 'book-1', format = 'ebook' } },
    }, '/books/open.epub')
    local summary = library:run()
    eq(summary.skipped, 1, 'old-format book skipped')
    eq(summary.unplaced, 1, 'unplaced counted')
    eq(settings['/books/open.epub'].flushed, 0, 'open book untouched')
    eq(settings['/books/old.epub'].data.annotations, nil, 'old book untouched')
    local state = settings['/books/other.epub'].data.storyteller_annotations
    eq(state.cursor, '0', 'cursor held so the item comes back when the book opens')
    assert(Library.message(summary):find('will be placed when you open'), 'message says so')
end)

print(string.format('1..%d', count))
