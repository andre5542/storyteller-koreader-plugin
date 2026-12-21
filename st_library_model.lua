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

-- "Ursula K. Le Guin" -> "Le Guin, Ursula K." is not something a split can
-- know, so Storyteller's own "file as" wins whenever the server sends it.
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
    local first, last = name:match("^(.-)%s+(%S+)$")
    if not first or first == "" then
        return name
    end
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
    entry.title_key = lower(entry.title)
    entry.finished = entry.status == "read"
    entry.series_label = entry.series_name and (entry.series_position
        and (entry.series_name .. " #" .. formatPosition(entry.series_position))
        or entry.series_name) or nil
    local search = { entry.title, entry.authors or "", entry.narrators or "", entry.series_name or "",
        table.concat(tags, " ") }
    entry.search_text = lower(table.concat(search, "\n"))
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

local function inRelation(relations, uuid)
    if type(relations) ~= "table" then
        return false
    end
    for _, relation in ipairs(relations) do
        if type(relation) == "table" and relation.uuid == uuid then
            return true
        end
    end
    return false
end

local function inCollection(book, uuid)
    return inRelation(book.collections, uuid)
end

-- options: query, status ("all" etc.), hide_finished, on_device_only,
-- readaloud_only, collection and series (uuids), and is_on_device(entry) for on_device_only.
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
        if keep and options.collection and not inCollection(entry.book, options.collection) then
            keep = false
        end
        if keep and options.series and not inRelation(entry.book.series, options.series) then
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
        if keep and options.on_device_only then
            keep = options.is_on_device and options.is_on_device(entry) or false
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
    return tostring(a.uuid) < tostring(b.uuid)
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
