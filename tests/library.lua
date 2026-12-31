-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Library view tests: sorting, grouping and filtering. Plain Lua 5.1 or
-- LuaJIT, no KOReader needed:
--   lua tests/library.lua
package.path = './?.lua;' .. package.path
package.loaded['socket'] = package.loaded['socket'] or { gettime = os.time }

local LM = require('st_library_model')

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
local function titles(entries)
    local out = {}
    for _, e in ipairs(entries) do table.insert(out, e.heading and ('[' .. e.heading .. ']') or e.title) end
    return table.concat(out, ' | ')
end

local function asset(extra)
    local a = { uuid = 'asset', filepath = '/library/x.epub', updatedAt = '2026-01-01T00:00:00.000Z' }
    for k, v in pairs(extra or {}) do a[k] = v end
    return a
end

local function book(t)
    t.ebook = t.ebook == nil and asset() or t.ebook
    return t
end

local BOOKS = {
    book{ uuid = 'dune', title = 'Dune', createdAt = '2026-03-02T10:00:00.000Z',
        authors = { { name = 'Frank Herbert', fileAs = 'Herbert, Frank' } },
        series = { { uuid = 's-dune', name = 'Dune', position = 1 } },
        tags = { { name = 'Science fiction' } },
        status = { name = 'Read' },
        position = { timestamp = 3000, locator = { locations = { totalProgression = 1 } } },
        readaloud = asset{ uuid = 'ra', status = 'ALIGNED' } },
    book{ uuid = 'messiah', title = 'Dune Messiah', createdAt = '2026-03-05T10:00:00.000Z',
        authors = { { name = 'Frank Herbert', fileAs = 'Herbert, Frank' } },
        series = { { uuid = 's-dune', name = 'Dune', position = 2 } },
        tags = { { name = 'Science fiction' } },
        status = { name = 'Reading' },
        position = { timestamp = 5000, locator = { locations = { totalProgression = 0.423 } } } },
    book{ uuid = 'earthsea', title = 'A Wizard of Earthsea', createdAt = '2025-11-20T10:00:00.000Z',
        authors = { { name = 'Ursula K. Le Guin', fileAs = 'Le Guin, Ursula K.' } },
        tags = { { name = 'Fantasy' } },
        status = { name = 'To read' } },
    book{ uuid = 'plongeur', title = 'Le Plongeur', createdAt = '2026-06-10T10:00:00.000Z',
        authors = { { name = 'Stéphane Larue' } },
        narrators = { { name = 'Mattieu Quesnel' } },
        position = { timestamp = 4000, locator = { locations = { totalProgression = 0.05 } } } },
    book{ uuid = 'pattern', title = 'A Pattern Language', createdAt = '2026-06-10T09:00:00.000Z',
        authors = { { name = 'Christopher Alexander' } } },
    -- Not downloadable: left out entirely.
    { uuid = 'audio-only', title = 'Audio only', audiobook = { uuid = 'a' } },
}

local entries = LM.entries(BOOKS)

test('only books with an EPUB to download are listed', function()
    eq(#entries, 5)
end)

test('date added sorts newest first by default', function()
    local list = LM.build(entries, { sort = 'date_added', descending = true })
    eq(titles(list), 'Le Plongeur | A Pattern Language | Dune Messiah | Dune | A Wizard of Earthsea')
end)

test('title sorts A to Z and Z to A', function()
    eq(titles(LM.build(entries, { sort = 'title' })),
        'A Pattern Language | A Wizard of Earthsea | Dune | Dune Messiah | Le Plongeur')
    eq(titles(LM.build(entries, { sort = 'title', descending = true })),
        'Le Plongeur | Dune Messiah | Dune | A Wizard of Earthsea | A Pattern Language')
end)

test('author by last name uses Storyteller\'s file-as, else the last word', function()
    eq(titles(LM.build(entries, { sort = 'author_last' })),
        'A Pattern Language | Dune | Dune Messiah | Le Plongeur | A Wizard of Earthsea')
    local e = LM.entry(BOOKS[4])
    eq(e.author_last, 'Larue, Stéphane')
end)

test('author by first name, with one author\'s series kept in order', function()
    eq(titles(LM.build(entries, { sort = 'author_first' })),
        'A Pattern Language | Dune | Dune Messiah | Le Plongeur | A Wizard of Earthsea')
end)

test('recently read lists only books read somewhere, latest first', function()
    eq(titles(LM.build(entries, { sort = 'recent', descending = true })), 'Dune Messiah | Le Plongeur | Dune')
end)

test('series sorts by series then number, books without one last', function()
    eq(titles(LM.build(entries, { sort = 'series' })),
        'Dune | Dune Messiah | A Pattern Language | A Wizard of Earthsea | Le Plongeur')
    -- Reversing the series order still keeps books without a series last.
    local reversed = LM.build(entries, { sort = 'series', descending = true })
    eq(reversed[1].title, 'Dune')
    eq(reversed[5].series_name, nil)
end)

test('genre uses the first tag', function()
    eq(titles(LM.build(entries, { sort = 'genre' })),
        'A Wizard of Earthsea | Dune | Dune Messiah | A Pattern Language | Le Plongeur')
end)

test('headings mark each new group in the list view', function()
    local rows = LM.withHeadings(LM.build(entries, { sort = 'series' }), 'series')
    eq(titles(rows), '[Dune] | Dune | Dune Messiah | [No series] | A Pattern Language | A Wizard of Earthsea | Le Plongeur')
    local by_title = LM.withHeadings(LM.build(entries, { sort = 'title' }), 'title')
    eq(titles(by_title), '[A] | A Pattern Language | A Wizard of Earthsea | [D] | Dune | Dune Messiah | [L] | Le Plongeur')
    eq(#LM.withHeadings(LM.build(entries, { sort = 'recent' }), 'recent'), 3, 'recent has no headings')
end)

test('date headings name the month', function()
    local label = LM.groupLabel('date_added', LM.entry(BOOKS[1]))
    eq(label, 'March 2026')
end)

test('search matches every word across title, author, narrator, series and tags', function()
    eq(titles(LM.build(entries, { sort = 'title', query = 'herbert messiah' })), 'Dune Messiah')
    eq(titles(LM.build(entries, { sort = 'title', query = 'QUESNEL' })), 'Le Plongeur')
    eq(titles(LM.build(entries, { sort = 'title', query = 'fantasy' })), 'A Wizard of Earthsea')
    eq(#LM.build(entries, { sort = 'title', query = 'nothing like this' }), 0)
end)

test('status filter treats books without a status as to read', function()
    eq(titles(LM.build(entries, { sort = 'title', status = 'to_read' })),
        'A Pattern Language | A Wizard of Earthsea | Le Plongeur')
    eq(titles(LM.build(entries, { sort = 'title', status = 'reading' })), 'Dune Messiah')
    eq(titles(LM.build(entries, { sort = 'title', status = 'read' })), 'Dune')
    eq(titles(LM.build(entries, { sort = 'title', hide_finished = true })),
        'A Pattern Language | A Wizard of Earthsea | Dune Messiah | Le Plongeur')
end)

test('read-aloud and series filters', function()
    eq(titles(LM.build(entries, { sort = 'title', readaloud_only = true })), 'Dune')
    eq(titles(LM.build(entries, { sort = 'title', series = 's-dune' })), 'Dune | Dune Messiah')
end)

-- Books on the device ----------------------------------------------------------

local local_books = {
    LM.localEntry{ path = '/books/Le Guin - Tehanu.epub', filename = 'Le Guin - Tehanu.epub', mtime = 2000,
        meta = { title = 'Tehanu', authors = { 'Ursula K. Le Guin' }, series = 'Earthsea', series_index = 4,
            keywords = { 'Fantasy', 'Classics' } },
        status = 'complete', percent = 1, last_open = 50 },
    LM.localEntry{ path = '/books/notes.pdf', filename = 'notes.pdf', mtime = 3000, status = 'new' },
    -- Downloaded from Storyteller: the server's names win. Its place came from here.
    LM.localEntry{ path = '/books/Dune Messiah [r].epub', filename = 'Dune Messiah [r].epub', mtime = 1000,
        meta = { title = 'Dune messiah (local copy)', authors = { 'F. Herbert' } },
        server = BOOKS[2], format = 'readaloud', status = 'reading', percent = 0.9, last_open = 3,
        synced = 5000 },
    LM.remoteEntry(BOOKS[3]),
}

test('local books use their own details, or the file name', function()
    local tehanu, pdf = local_books[1], local_books[2]
    eq(tehanu.title, 'Tehanu')
    eq(tehanu.author_last, 'Le Guin, Ursula K.')
    eq(LM.localEntry{ path = 'p', meta = { authors = { 'Antoine de Saint-Exupéry' } } }.author_last, 'de Saint-Exupéry, Antoine')
    eq(tehanu.series_label, 'Earthsea #4')
    eq(tehanu.genre, 'Fantasy')
    eq(tehanu.status, 'read')
    eq(tehanu.finished, true)
    eq(tehanu.read_ts, 50000)
    eq(pdf.title, 'notes')
    eq(pdf.status, nil)
    eq(pdf.storyteller, false)
end)

test('a Storyteller download keeps the server\'s details and this device\'s progress', function()
    local messiah = local_books[3]
    eq(messiah.title, 'Dune Messiah')
    eq(messiah.author_last, 'Herbert, Frank')
    eq(messiah.series_label, 'Dune #2')
    eq(messiah.progress, 0.9)
    eq(messiah.readaloud, true)
    eq(messiah.storyteller, true)
    eq(messiah.created, 1000, 'date added is when the file arrived')
    eq(messiah.read_ts, 5000, 'the server read it later than this device')
    eq(messiah.path, '/books/Dune Messiah [r].epub')
end)

test('a later place from another device shows, until this one has it', function()
    local function progress(fields)
        local record = { path = 'p', server = BOOKS[2], format = 'ebook', status = 'reading', percent = 0.2 }
        for k, v in pairs(fields) do record[k] = v end
        return LM.localEntry(record).progress
    end
    -- The server's place is 42.3%, saved at 5000 ms.
    eq(progress{ synced = 2000, last_open = 3 }, 0.423, 'read further on the phone')
    eq(progress{}, 0.423, 'never synced here')
    eq(progress{ synced = 5000, last_open = 3 }, 0.2, 'the place was sent from here, or taken')
    eq(progress{ synced = 6000, last_open = 3 }, 0.2, 'read here since, not sent yet')
    eq(progress{ synced = 2000, last_open = 6 }, 0.2, 'opened here since, without a sync')
    eq(progress{ synced = 2000, status = 'complete', percent = 1 }, 1, 'finished here')
    eq(progress{ synced = 2000, server = BOOKS[3] }, 0.2, 'no place on the server')
end)

test('books not on the device show only when asked for', function()
    eq(titles(LM.build(local_books, { sort = 'title' })), 'Dune Messiah | notes | Tehanu')
    eq(titles(LM.build(local_books, { sort = 'title', include_remote = true })),
        'A Wizard of Earthsea | Dune Messiah | notes | Tehanu')
    eq(titles(LM.build(local_books, { sort = 'title', storyteller_only = true })), 'Dune Messiah')
    eq(titles(LM.build(local_books, { sort = 'series' })), 'Dune Messiah | Tehanu | notes')
    eq(titles(LM.build(local_books, { sort = 'date_added', descending = true })), 'notes | Tehanu | Dune Messiah')
    eq(titles(LM.build(local_books, { sort = 'recent', descending = true })), 'Tehanu | Dune Messiah')
    eq(titles(LM.build(local_books, { sort = 'title', query = 'notes.pdf' })), 'notes')
end)

test('progress text matches CrossPoint\'s percent', function()
    local byId = {}
    for _, e in ipairs(entries) do byId[e.uuid] = e end
    eq(LM.progressText(byId.dune), 'Read')
    eq(LM.progressText(byId.messiah), '42%')
    eq(LM.progressText(byId.plongeur), '5%')
    eq(LM.progressText(byId.pattern), nil)
    eq(byId.dune.series_label, 'Dune #1')
end)

test('odd server data does not break the view', function()
    local odd = LM.entries{
        book{ uuid = 'x', title = '', authors = { {} }, series = { { name = 'S', position = '2.5' } },
            tags = { 'Plain string tag' }, status = 'reading', createdAt = 'not a date' },
    }
    eq(#odd, 1)
    eq(odd[1].title, 'Untitled')
    eq(odd[1].series_label, 'S #2.5')
    eq(odd[1].genre, 'Plain string tag')
    eq(odd[1].status, 'reading')
    eq(LM.groupLabel('date_added', odd[1]), 'Unknown date')
    eq(LM.groupLabel('title', odd[1]), 'U')
    for _, sort in ipairs(LM.SORTS) do LM.build(odd, { sort = sort }) end
end)

print(count .. ' tests passed')
