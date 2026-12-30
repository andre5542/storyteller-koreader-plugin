-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Sorting, grouping and filtering for the library view. No UI and no I/O here,
-- so tests/library.lua can run it with plain Lua.

local Models = require("st_models")

local LibraryModel = {}

-- Same sorts, in the same order, as CrossPoint/CrossInk's Library screen.
LibraryModel.SORTS = { "date_added", "title", "author_last", "author_first", "recent", "series", "genre" }

LibraryModel.SORT_LABELS = {
    date_added = "Date added",
    title = "Title",
    author_last = "Author (last name)",
    author_first = "Author (first name)",
    recent = "Recently read",
    series = "Series",
    genre = "Genre",
}

-- The direction a sort starts in when it is picked, as on CrossPoint.
LibraryModel.DEFAULT_DESCENDING = {
    date_added = true,
    recent = true,
}

LibraryModel.STATUS_FILTERS = { "all", "to_read", "reading", "read" }

LibraryModel.STATUS_FILTER_LABELS = {
    all = "All",
    to_read = "To read",
    reading = "Reading",
    read = "Read",
}

local STATUS_NAMES = {
    ["to read"] = "to_read",
    ["reading"] = "reading",
    ["read"] = "read",
}

local function nonEmpty(value)
    return type(value) == "string" and value:match("%S") ~= nil
end

local function lower(value)
    return string.lower(tostring(value or ""))
end

local function trim(value)
    return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- First UTF-8 character, upper-cased when it is ASCII.
local function firstChar(value)
    local text = trim(value)
    local char = text:match("^[%z\1-\127\194-\244][\128-\191]*")
    if not char or char == "" then
        return "#"
    end
    if char:match("^%d$") then
        return "#"
    end
    if #char == 1 then
        return char:upper()
    end
    return char
end

local function nameList(list)
    local names = {}
    if type(list) ~= "table" then
        return names
    end
    for _, item in ipairs(list) do
        local name = type(item) == "table" and item.name or item
        if nonEmpty(name) then
            table.insert(names, trim(name))
        end
    end
    return names
end

local PARTICLES = {
    ["de"] = true, ["du"] = true, ["des"] = true, ["la"] = true, ["le"] = true,
    ["van"] = true, ["von"] = true, ["der"] = true, ["den"] = true, ["di"] = true,
    ["da"] = true, ["del"] = true, ["della"] = true, ["dos"] = true, ["st."] = true,
    ["saint"] = true, ["ten"] = true, ["ter"] = true,
}

-- Storyteller's own "file as" wins whenever the server sends it; otherwise
-- the last word, with any particle before it, is the last name.
local function lastFirst(author)
    if type(author) ~= "table" then
        return nil
    end
    if nonEmpty(author.fileAs) then
        return trim(author.fileAs)
    end
    local name = trim(author.name)
    if name == "" then
        return nil
    end
    if name:find(",", 1, true) then
        return name
    end
    local words = {}
    for word in name:gmatch("%S+") do table.insert(words, word) end
    if #words < 2 then
        return name
    end
    -- "Ursula K. Le Guin", "Antoine de Saint-Exupéry": a particle before
    -- the last word belongs to the last name.
    local split = #words
    while split > 2 and PARTICLES[lower(words[split - 1])] do
        split = split - 1
    end
    local first = table.concat(words, " ", 1, split - 1)
    local last = table.concat(words, " ", split)
    return last .. ", " .. first
end

local function firstAuthor(book)
    if type(book.authors) ~= "table" then
        return nil
    end
    for _, author in ipairs(book.authors) do
        if type(author) == "table" and nonEmpty(author.name) then
            return author
        end
    end
    return nil
end

local function firstSeries(book)
    if type(book.series) ~= "table" then
        return nil
    end
    local best
    for _, relation in ipairs(book.series) do
        if type(relation) == "table" and nonEmpty(relation.name) then
            -- Storyteller marks the series a book is "featured" in; prefer it.
            if relation.featured == true then
                return relation
            end
            best = best or relation
        end
    end
    return best
end

local function totalProgression(position)
    local locator = type(position) == "table" and position.locator
    local locations = type(locator) == "table" and locator.locations
    local value = type(locations) == "table" and tonumber(locations.totalProgression)
    if not value then
        return nil
    end
    if value < 0 then value = 0 end
    if value > 1 then value = 1 end
    return value
end

local function coverSha(book)
    for _, key in ipairs({ "ebook", "readaloud" }) do
        local relation = book[key]
        local cover = type(relation) == "table" and relation.cover
        if type(cover) == "table" and type(cover.sha256) == "string" and cover.sha256:match("^%x+$") then
            return cover.sha256:lower()
        end
    end
    return nil
end

local function formatPosition(value)
    if not value then
        return nil
    end
    if value == math.floor(value) then
        return string.format("%d", value)
    end
    return (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
end

function LibraryModel.statusKey(book)
    local status = type(book) == "table" and book.status
    local name = type(status) == "table" and status.name or status
    return STATUS_NAMES[lower(trim(name))]
end

-- Everything the view sorts, filters and draws by, computed once per book.
function LibraryModel.entry(book)
    local author = firstAuthor(book)
    local series = firstSeries(book)
    local tags = nameList(book.tags)
    local narrators = nameList(book.narrators)
    local entry = {
        book = book,
        uuid = book.uuid,
        title = Models.bookTitle(book),
        authors = Models.authorText(book),
        narrators = #narrators > 0 and table.concat(narrators, ", ") or nil,
        author_first = author and trim(author.name) or nil,
        author_last = lastFirst(author),
        series_name = series and trim(series.name) or nil,
        series_uuid = series and series.uuid or nil,
        series_position = series and tonumber(series.position) or nil,
        genre = tags[1],
        tags = tags,
        created = Models.parseDate(book.createdAt) or 0,
        read_ts = Models.positionTimestamp(book.position),
        progress = totalProgression(book.position),
        status = LibraryModel.statusKey(book),
        readaloud = Models.isDownloadableRelation(book, "readaloud"),
        ebook = Models.isDownloadableRelation(book, "ebook"),
        audiobook = type(book.audiobook) == "table",
        cover_sha = coverSha(book),
    }
    entry.key = book.uuid
    entry.collections = {}
    if type(book.collections) == "table" then
        for _, relation in ipairs(book.collections) do
            if type(relation) == "table" and relation.uuid then
                table.insert(entry.collections, relation.uuid)
            end
        end
    end
    LibraryModel.finish(entry)
    return entry
end

-- Fills the keys every entry needs once its fields are set.
function LibraryModel.finish(entry)
    entry.series_key = entry.series_uuid or (entry.series_name and lower(entry.series_name)) or nil
    entry.title_key = lower(entry.title)
    entry.finished = entry.status == "read"
    entry.series_label = entry.series_name and (entry.series_position
        and (entry.series_name .. " #" .. formatPosition(entry.series_position))
        or entry.series_name) or nil
    local search = { entry.title, entry.authors or "", entry.narrators or "", entry.series_name or "",
        table.concat(entry.tags or {}, " ") }
    entry.search_text = lower(table.concat(search, "\n"))
    return entry
end

local LOCAL_STATUS = {
    complete = "read",
    reading = "reading",
    abandoned = "reading",
}

-- A book file on the device. record holds what KOReader knows about it:
--   path, filename, mtime (seconds), meta (title, authors, series,
--   series_index, keywords, language from the book itself), status and
--   percent (KOReader's own progress, status "new" if never opened),
--   last_open (seconds, from History), and for books downloaded from
--   Storyteller, server (the server's book), format and synced (ms, the
--   time of the last place this device sent, took or still has to send).
-- Storyteller's details win for names, series and tags. Once the book has
-- been opened here, this device's progress wins, unless another device
-- saved a later place that this one has not taken yet.
function LibraryModel.localEntry(record)
    local entry
    if type(record.server) == "table" then
        entry = LibraryModel.entry(record.server)
        entry.uuid = record.server.uuid
    else
        local meta = record.meta or {}
        local authors = {}
        for _, name in ipairs(meta.authors or {}) do
            if nonEmpty(name) then table.insert(authors, { name = trim(name) }) end
        end
        local author = authors[1]
        local tags = {}
        for _, tag in ipairs(meta.keywords or {}) do
            if nonEmpty(tag) then table.insert(tags, trim(tag)) end
        end
        local series_position = tonumber(meta.series_index)
        local title = nonEmpty(meta.title) and trim(meta.title)
            or tostring(record.filename or "Untitled"):gsub("%.[^.]+$", "")
        entry = {
            title = title,
            authors = #authors > 0 and table.concat(nameList(authors), ", ") or nil,
            author_first = author and author.name or nil,
            author_last = lastFirst(author),
            series_name = nonEmpty(meta.series) and trim(meta.series) or nil,
            series_position = series_position,
            genre = tags[1],
            tags = tags,
            read_ts = 0,
            collections = {},
            ebook = true,
            readaloud = false,
            audiobook = false,
        }
        entry.series_label = entry.series_name and (series_position
            and (entry.series_name .. " #" .. formatPosition(series_position))
            or entry.series_name) or nil
    end
    entry.key = record.path
    entry.path = record.path
    entry.remote = false
    entry.storyteller = type(record.server) == "table" or record.format ~= nil
    entry.created = tonumber(record.mtime) or 0
    if record.format then
        entry.readaloud = record.format == "readaloud"
        entry.ebook = record.format ~= "readaloud"
    end
    local opened = record.status ~= nil and record.status ~= "new"
    if opened then
        entry.status = LOCAL_STATUS[record.status] or "reading"
        local seen = math.max(tonumber(record.synced) or 0, (tonumber(record.last_open) or 0) * 1000)
        local elsewhere = entry.progress and entry.status ~= "read" and (entry.read_ts or 0) > seen
        if tonumber(record.percent) and not elsewhere then
            local value = tonumber(record.percent)
            entry.progress = value < 0 and 0 or (value > 1 and 1 or value)
        end
    end
    if tonumber(record.last_open) and record.last_open * 1000 > (entry.read_ts or 0) then
        entry.read_ts = record.last_open * 1000
    end
    entry.finished = entry.status == "read"
    LibraryModel.finish(entry)
    local search = { entry.title, entry.authors or "", entry.narrators or "", entry.series_name or "",
        table.concat(entry.tags or {}, " "), tostring(record.filename or "") }
    entry.search_text = lower(table.concat(search, "\n"))
    return entry
end

-- A Storyteller book that is not on the device.
function LibraryModel.remoteEntry(book)
    local entry = LibraryModel.entry(book)
    entry.remote = true
    entry.storyteller = true
    return entry
end

function LibraryModel.entries(books)
    local result = {}
    if type(books) ~= "table" then
        return result
    end
    for _, book in ipairs(books) do
        if type(book) == "table" and book.uuid and Models.hasDownloadableFormat(book) then
            table.insert(result, LibraryModel.entry(book))
        end
    end
    return result
end

local function queryWords(query)
    local words = {}
    for word in lower(query):gmatch("%S+") do
        table.insert(words, word)
    end
    return words
end

local function listHas(list, value)
    for _, item in ipairs(list or {}) do
        if item == value then return true end
    end
    return false
end

-- options: query, status ("all" etc.), hide_finished, readaloud_only,
-- storyteller_only, include_remote (Storyteller books not on the device),
-- collection (uuid) and series (an entry's series_key).
function LibraryModel.filter(entries, options)
    options = options or {}
    local words = queryWords(options.query or "")
    local status = options.status
    if status == "all" then status = nil end
    local result = {}
    for _, entry in ipairs(entries) do
        local keep = true
        if status and entry.status ~= status then
            -- Books with no status yet count as "To read", as on Storyteller's web page.
            keep = status == "to_read" and entry.status == nil
        end
        if keep and options.hide_finished and entry.finished then
            keep = false
        end
        if keep and options.readaloud_only and not entry.readaloud then
            keep = false
        end
        if keep and options.collection and not listHas(entry.collections, options.collection) then
            keep = false
        end
        if keep and options.series and entry.series_key ~= options.series then
            keep = false
        end
        if keep and entry.remote and not options.include_remote then
            keep = false
        end
        if keep and options.storyteller_only and not entry.storyteller then
            keep = false
        end
        if keep then
            for _, word in ipairs(words) do
                if not entry.search_text:find(word, 1, true) then
                    keep = false
                    break
                end
            end
        end
        if keep then
            table.insert(result, entry)
        end
    end
    return result
end

-- Primary key for a sort, or nil when a book has none (no series, never read...).
-- Books without a key always go last, whichever way the sort runs.
local function primaryKey(sort, entry)
    if sort == "date_added" then
        return entry.created
    elseif sort == "title" then
        return entry.title_key
    elseif sort == "author_last" then
        return entry.author_last and lower(entry.author_last)
    elseif sort == "author_first" then
        return entry.author_first and lower(entry.author_first)
    elseif sort == "recent" then
        return entry.read_ts > 0 and entry.read_ts or nil
    elseif sort == "series" then
        return entry.series_name and lower(entry.series_name)
    elseif sort == "genre" then
        return entry.genre and lower(entry.genre)
    end
    return entry.title_key
end

local function tieBreak(sort, a, b)
    if sort == "series" and a.series_name and b.series_name then
        local ap, bp = a.series_position, b.series_position
        if ap and bp and ap ~= bp then return ap < bp end
        if ap and not bp then return true end
        if bp and not ap then return false end
    elseif (sort == "author_last" or sort == "author_first") then
        -- Within one author, keep each series together and in order.
        local as, bs = a.series_name and lower(a.series_name), b.series_name and lower(b.series_name)
        if as ~= bs then
            if as and bs then return as < bs end
            return as ~= nil
        end
        local ap, bp = a.series_position, b.series_position
        if ap and bp and ap ~= bp then return ap < bp end
    end
    if a.title_key ~= b.title_key then
        return a.title_key < b.title_key
    end
    return tostring(a.key or a.uuid) < tostring(b.key or b.uuid)
end

function LibraryModel.sort(entries, sort, descending)
    local keys = {}
    for _, entry in ipairs(entries) do
        keys[entry] = primaryKey(sort, entry)
    end
    table.sort(entries, function(a, b)
        local ak, bk = keys[a], keys[b]
        if ak == nil and bk ~= nil then return false end
        if bk == nil and ak ~= nil then return true end
        if ak ~= nil and ak ~= bk then
            if descending then return ak > bk end
            return ak < bk
        end
        return tieBreak(sort, a, b)
    end)
    return entries
end

-- Like CrossPoint's "Recently opened", this sort lists only books read somewhere.
function LibraryModel.build(entries, options)
    options = options or {}
    local sort = options.sort or "date_added"
    local filtered = LibraryModel.filter(entries, options)
    if sort == "recent" then
        local read = {}
        for _, entry in ipairs(filtered) do
            if entry.read_ts > 0 then table.insert(read, entry) end
        end
        filtered = read
    end
    return LibraryModel.sort(filtered, sort, options.descending)
end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
    "August", "September", "October", "November", "December" }

-- Heading shown above a run of books in the list view, or nil for no headings.
function LibraryModel.groupLabel(sort, entry)
    if sort == "date_added" then
        if not entry.created or entry.created <= 0 then
            return "Unknown date"
        end
        local date = os.date("*t", entry.created)
        return MONTHS[date.month] .. " " .. date.year
    elseif sort == "title" then
        return firstChar(entry.title)
    elseif sort == "author_last" then
        return entry.author_last or "Unknown author"
    elseif sort == "author_first" then
        return entry.author_first or "Unknown author"
    elseif sort == "series" then
        return entry.series_name or "No series"
    elseif sort == "genre" then
        return entry.genre or "No genre"
    end
    return nil
end

-- Interleaves { heading = "..." } rows before each new group.
function LibraryModel.withHeadings(entries, sort)
    local rows = {}
    local previous
    for _, entry in ipairs(entries) do
        local label = LibraryModel.groupLabel(sort, entry)
        if label and label ~= previous then
            table.insert(rows, { heading = label })
            previous = label
        end
        table.insert(rows, entry)
    end
    return rows
end

function LibraryModel.progressText(entry)
    if entry.finished then
        return "Read"
    end
    if entry.progress and entry.progress > 0 then
        local percent = math.floor(entry.progress * 100 + 0.5)
        if percent >= 100 then percent = 99 end
        if percent < 1 then percent = 1 end
        return tostring(percent) .. "%"
    end
    if entry.status == "reading" then
        return "Reading"
    end
    return nil
end

return LibraryModel
