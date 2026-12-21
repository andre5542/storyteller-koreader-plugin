-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A library screen modelled on CrossPoint/CrossInk's Library: a grid of
-- covers (or a list with group headings), CrossPoint's seven sorts, search and
-- filters. Tap a book to open it (downloading it first if needed), hold it for
-- more. The last library seen is kept on the device, so the screen opens at
-- once and works without Wi-Fi for books already downloaded.

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextViewer = require("ui/widget/textviewer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local rapidjson = require("rapidjson")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local Covers = require("st_covers")
local LibraryModel = require("st_library_model")
local Models = require("st_models")

local CHECK = " \u{2713}"

local DEFAULT_SETTINGS = {
    view = "grid",
    sort = "date_added",
    descending = true,
    status = "all",
    hide_finished = false,
    on_device_only = false,
    readaloud_only = false,
}

local function checked(text, on)
    return on and (text .. CHECK) or text
end

local function directionLabel(sort, descending)
    if sort == "date_added" or sort == "recent" then
        return descending and _("newest first") or _("oldest first")
    end
    return descending and _("Z–A") or _("A–Z")
end

---------------------------------------------------------------------------
-- Cover widgets
---------------------------------------------------------------------------

-- Fits a 2:3 book shape inside a box.
local function bookShape(max_w, max_h)
    local h = max_h
    local w = math.floor(h * 2 / 3)
    if w > max_w then
        w = max_w
        h = math.floor(w * 3 / 2)
    end
    return math.max(1, w), math.max(1, h)
end

-- A plain cover with the title and author, for books without an image yet.
local function fakeCover(entry, max_w, max_h, small)
    local w, h = bookShape(max_w, max_h)
    local border = Size.border.thin
    local padding = small and Size.padding.tiny or Size.padding.default
    local inner_w = math.max(1, w - 2 * (border + padding))
    local inner_h = math.max(1, h - 2 * (border + padding))
    local title_size = small and 12 or 17
    local group = VerticalGroup:new{
        align = "center",
        TextBoxWidget:new{
            text = entry.title,
            face = Font:getFace("cfont", title_size),
            bold = true,
            width = inner_w,
            alignment = "center",
            height = small and inner_h or math.floor(inner_h * 0.62),
            height_overflow_show_ellipsis = true,
        },
    }
    if not small and entry.authors then
        table.insert(group, VerticalSpan:new{ width = Size.padding.default })
        table.insert(group, TextBoxWidget:new{
            text = entry.authors,
            face = Font:getFace("cfont", 14),
            width = inner_w,
            alignment = "center",
            height = math.floor(inner_h * 0.3),
            height_overflow_show_ellipsis = true,
        })
    end
    return FrameContainer:new{
        width = w,
        height = h,
        bordersize = border,
        padding = padding,
        background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            group,
        },
    }, w, h
end

-- Returns the cover widget and its size.
local function coverWidget(covers, entry, max_w, max_h, small)
    local path = covers:cached(entry)
    if path then
        local border = Size.border.thin
        local ok, image = pcall(function()
            local widget = ImageWidget:new{
                file = path,
                width = max_w - 2 * border,
                height = max_h - 2 * border,
                scale_factor = 0,
                file_do_cache = false,
            }
            widget:getSize() -- decode and scale now, so a bad file falls back below
            -- Re-wrap the scaled bitmap with no box around it, so the border
            -- hugs the cover. The new widget owns (and frees) the bitmap.
            local bb = widget._bb
            widget._bb = nil
            return ImageWidget:new{ image = bb }
        end)
        if ok and image then
            local size = image:getSize()
            return FrameContainer:new{
                bordersize = border,
                padding = 0,
                margin = 0,
                image,
            }, size.w + 2 * border, size.h + 2 * border
        end
        -- Keep a bad file from being fetched again on every page turn.
        logger.warn("Storyteller library: unreadable cover", path)
        os.remove(path)
        local marker = io.open(covers:missingMarker(entry), "wb")
        if marker then marker:close() end
        entry._cover_path = false
    end
    return fakeCover(entry, max_w, max_h, small)
end

---------------------------------------------------------------------------
-- Grid cell: a cover, and under it the progress and whether it is on the device
---------------------------------------------------------------------------

local GridItem = InputContainer:extend{
    entry = nil,
    width = nil,
    height = nil,
    menu = nil,
}

function GridItem:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = self.dimen } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    local library = self.menu.library
    local face = Font:getFace("cfont", 15)
    local footer_h = math.floor(TextWidget:new{ text = "0%", face = face }:getSize().h)
    local box_w = self.width
    local box_h = math.max(1, self.height - footer_h)
    local cover, cover_w, cover_h = coverWidget(library.covers, self.entry, box_w, box_h, false)
    self.cover_rect = {
        x = math.floor((box_w - cover_w) / 2),
        y = math.floor((box_h - cover_h) / 2),
        w = cover_w,
        h = cover_h,
    }
    local footer = HorizontalGroup:new{ align = "center" }
    if library:isOnDevice(self.entry) then
        table.insert(footer, IconWidget:new{
            icon = "check",
            width = math.floor(footer_h * 0.8),
            height = math.floor(footer_h * 0.8),
        })
        table.insert(footer, HorizontalSpan:new{ width = Size.span.horizontal_small })
    end
    local progress = LibraryModel.progressText(self.entry)
    if progress then
        table.insert(footer, TextWidget:new{
            text = progress,
            face = face,
            max_width = box_w - footer_h,
        })
    end
    self[1] = VerticalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = box_w, h = box_h }, cover },
        CenterContainer:new{ dimen = Geom:new{ w = box_w, h = footer_h }, footer },
    }
end

function GridItem:paintTo(bb, x, y)
    InputContainer.paintTo(self, bb, x, y)
    if self.entry.finished then
        local mark = self.menu:cornerMark(self.cover_rect.w)
        local mark_w = mark:getSize().w
        mark:paintTo(bb, x + self.cover_rect.x + self.cover_rect.w - mark_w, y + self.cover_rect.y)
    end
end

function GridItem:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function GridItem:onHoldSelect()
    self.menu:onMenuHold(self.entry)
    return true
end

---------------------------------------------------------------------------
-- List row: small cover, title, author and series, then status details
---------------------------------------------------------------------------

local ListItem = InputContainer:extend{
    entry = nil,
    width = nil,
    height = nil,
    menu = nil,
}

function ListItem:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = self.dimen } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    local library = self.menu.library
    local entry = self.entry
    local line_h = Size.line.thin
    local row_h = self.height - line_h
    local pad = Size.padding.large
    local cover_box_h = row_h - 2 * Size.padding.small
    local cover_box_w = math.floor(cover_box_h * 2 / 3)
    local cover = coverWidget(library.covers, entry, cover_box_w, cover_box_h, true)
    local text_w = self.width - cover_box_w - 3 * pad

    local details = {}
    local progress = LibraryModel.progressText(entry)
    if progress then table.insert(details, progress) end
    if entry.readaloud then table.insert(details, _("Read-aloud")) end
    if library:isOnDevice(entry) then table.insert(details, _("Downloaded")) end
    local second = {}
    if entry.authors then table.insert(second, entry.authors) end
    if entry.series_label then table.insert(second, entry.series_label) end

    local text = VerticalGroup:new{
        align = "left",
        TextWidget:new{
            text = entry.title,
            face = Font:getFace("cfont", 20),
            bold = true,
            max_width = text_w,
        },
    }
    if #second > 0 then
        table.insert(text, TextWidget:new{
            text = table.concat(second, " · "),
            face = Font:getFace("cfont", 16),
            max_width = text_w,
        })
    end
    if #details > 0 then
        table.insert(text, TextWidget:new{
            text = table.concat(details, " · "),
            face = Font:getFace("cfont", 14),
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
            max_width = text_w,
        })
    end

    self[1] = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = pad },
            CenterContainer:new{ dimen = Geom:new{ w = cover_box_w, h = row_h }, cover },
            HorizontalSpan:new{ width = pad },
            LeftContainer:new{ dimen = Geom:new{ w = text_w, h = row_h }, text },
        },
        LineWidget:new{
            dimen = Geom:new{ w = self.width, h = line_h },
            background = Blitbuffer.COLOR_LIGHT_GRAY,
        },
    }
end

ListItem.onTapSelect = GridItem.onTapSelect
ListItem.onHoldSelect = GridItem.onHoldSelect

local function headingWidget(text, width, height)
    local pad = Size.padding.large
    return LeftContainer:new{
        dimen = Geom:new{ w = width, h = height },
        HorizontalGroup:new{
            HorizontalSpan:new{ width = pad },
            TextWidget:new{
                text = text,
                face = Font:getFace("cfont", 17),
                bold = true,
                max_width = width - 2 * pad,
            },
        },
    }
end

---------------------------------------------------------------------------
-- The menu: KOReader's Menu (title bar, page footer, swipes, keys) with our own pages
---------------------------------------------------------------------------

local LibraryMenu = Menu:extend{
    library = nil,
    is_borderless = true,
    is_popout = false,
    covers_fullscreen = true,
    title_bar_fm_style = true,
    title_bar_left_icon = "appbar.menu",
}

function LibraryMenu:cornerMark(cover_w)
    local size = math.max(8, math.floor(cover_w / 6))
    if not self._mark or self._mark_size ~= size then
        if self._mark then self._mark:free() end
        self._mark = IconWidget:new{
            icon = "dogear.complete",
            alpha = true,
            width = size,
            height = size,
        }
        self._mark_size = size
    end
    return self._mark
end

function LibraryMenu:_recalculateDimen()
    local top = 0
    if self.title_bar and not self.no_title then
        top = self.title_bar:getHeight()
    end
    local bottom = 0
    if self.page_return_arrow and self.page_info_text then
        bottom = math.max(self.page_return_arrow:getSize().h, self.page_info_text:getSize().h)
            + Size.padding.button
    end
    self.available_height = self.inner_dimen.h - top - bottom
    local portrait = Screen:getWidth() <= Screen:getHeight()
    local count = #self.item_table
    self.pages = {}
    if self.library.settings.view == "grid" then
        -- 3x3 like CrossPoint's grid in portrait; 4x2 in landscape.
        self.nb_cols = portrait and 3 or 4
        self.nb_rows = portrait and 3 or 2
        self.item_margin = Screen:scaleBySize(10)
        self.item_width = math.floor((self.inner_dimen.w - (1 + self.nb_cols) * self.item_margin) / self.nb_cols)
        self.item_height = math.floor((self.available_height - (1 + self.nb_rows) * self.item_margin) / self.nb_rows)
        self.perpage = self.nb_cols * self.nb_rows
        for first = 1, count, self.perpage do
            table.insert(self.pages, { first = first, last = math.min(count, first + self.perpage - 1) })
        end
    else
        local rows = portrait and 7 or 4
        self.row_height = math.floor(self.available_height / rows)
        self.heading_height = math.floor(self.row_height * 0.5)
        self.perpage = rows
        local first, used = 1, 0
        local index = 1
        while index <= count do
            local item = self.item_table[index]
            local h = item.heading and self.heading_height or self.row_height
            -- Never end a page on a heading: carry it to the next page.
            local next_item = self.item_table[index + 1]
            local need = h
            if item.heading and next_item and not next_item.heading then
                need = h + self.row_height
            end
            if used > 0 and used + need > self.available_height then
                table.insert(self.pages, { first = first, last = index - 1 })
                first, used = index, 0
            end
            used = used + h
            index = index + 1
        end
        if first <= count then
            table.insert(self.pages, { first = first, last = count })
        end
    end
    self.page_num = math.max(1, #self.pages)
    if self.page > self.page_num then self.page = self.page_num end
    if self.page < 1 then self.page = 1 end
end

function LibraryMenu:getPageNumber(item_number)
    for page, range in ipairs(self.pages or {}) do
        if item_number <= range.last then return page end
    end
    return 1
end

function LibraryMenu:currentEntries()
    local range = self.pages and self.pages[self.page]
    local result = {}
    if not range then return result end
    for index = range.first, range.last do
        local item = self.item_table[index]
        if item and not item.heading then table.insert(result, item) end
    end
    return result
end

function LibraryMenu:updateItems(select_number, no_recalculate_dimen)
    local old_dimen = self.dimen and self.dimen:copy()
    self.layout = {}
    self.item_group:clear()
    if not no_recalculate_dimen or not self.pages then
        self:_recalculateDimen()
    end
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.content_group:resetLayout()

    local range = self.pages[self.page]
    if not range then
        table.insert(self.item_group, CenterContainer:new{
            dimen = Geom:new{ w = self.inner_dimen.w, h = self.available_height },
            TextBoxWidget:new{
                text = self.library:emptyText(),
                face = Font:getFace("cfont", 20),
                width = math.floor(self.inner_dimen.w * 0.8),
                alignment = "center",
            },
        })
    elseif self.library.settings.view == "grid" then
        local row
        local line_layout
        for index = range.first, range.last do
            local slot = index - range.first + 1
            if slot % self.nb_cols == 1 or self.nb_cols == 1 then
                if line_layout then table.insert(self.layout, line_layout) end
                line_layout = {}
                table.insert(self.item_group, VerticalSpan:new{ width = self.item_margin })
                row = HorizontalGroup:new{}
                table.insert(self.item_group, LeftContainer:new{
                    dimen = Geom:new{ w = self.inner_dimen.w, h = self.item_height },
                    row,
                })
                table.insert(row, HorizontalSpan:new{ width = self.item_margin })
            end
            local item = GridItem:new{
                entry = self.item_table[index],
                width = self.item_width,
                height = self.item_height,
                menu = self,
                show_parent = self.show_parent,
            }
            table.insert(row, item)
            table.insert(row, HorizontalSpan:new{ width = self.item_margin })
            table.insert(line_layout, item)
        end
        if line_layout then table.insert(self.layout, line_layout) end
    else
        for index = range.first, range.last do
            local entry = self.item_table[index]
            if entry.heading then
                table.insert(self.item_group, headingWidget(entry.heading, self.inner_dimen.w, self.heading_height))
            else
                local item = ListItem:new{
                    entry = entry,
                    width = self.inner_dimen.w,
                    height = self.row_height,
                    menu = self,
                    show_parent = self.show_parent,
                }
                table.insert(self.item_group, item)
                table.insert(self.layout, { item })
            end
        end
    end

    self:updatePageInfo(select_number)
    Menu.mergeTitleBarIntoLayout(self)
    self.show_parent.dithered = true
    UIManager:setDirty(self.show_parent, function()
        local refresh_dimen = old_dimen and old_dimen:combine(self.dimen) or self.dimen
        return "ui", refresh_dimen, true
    end)
    self.library:onPageShown()
end

function LibraryMenu:onMenuSelect(entry)
    if entry and not entry.heading then
        self.library:openBook(entry)
    end
    return true
end

function LibraryMenu:onMenuHold(entry)
    if entry and not entry.heading then
        self.library:showBookMenu(entry)
    end
    return true
end

function LibraryMenu:onLeftButtonTap()
    self.library:showOptions()
end

function LibraryMenu:onLeftButtonHold()
    self.library:showSearch()
end

-- Opening a book closes the library, as it does the file browser.
function LibraryMenu:onShowingReader()
    self.dithered = nil
    UIManager:nextTick(function()
        if self.library.menu == self then
            self:onCloseAllMenus()
        end
    end)
end
LibraryMenu.onSetupShowReader = LibraryMenu.onShowingReader

function LibraryMenu:onCloseWidget()
    if self._mark then
        self._mark:free()
        self._mark = nil
    end
    self.library:onMenuClosed(self)
    Menu.onCloseWidget(self)
end

---------------------------------------------------------------------------
-- The library: data, settings and actions
---------------------------------------------------------------------------

local Library = {}

function Library:new(plugin)
    local obj = {
        plugin = plugin,
        covers = Covers:new(plugin),
        entries = {},
        collections = {},
        loaded = false,
        loading = false,
        menu = nil,
    }
    setmetatable(obj, { __index = self })
    obj.settings = obj:loadSettings()
    return obj
end

function Library:loadSettings()
    local saved = self.plugin.config:get("library")
    local settings = {}
    for key, value in pairs(DEFAULT_SETTINGS) do
        settings[key] = value
    end
    if type(saved) == "table" then
        for key, value in pairs(saved) do
            if DEFAULT_SETTINGS[key] ~= nil and type(value) == type(DEFAULT_SETTINGS[key]) then
                settings[key] = value
            elseif key == "collection" and type(value) == "string" then
                settings.collection = value
            end
        end
    end
    if not LibraryModel.SORT_LABELS[settings.sort] then settings.sort = DEFAULT_SETTINGS.sort end
    if settings.view ~= "grid" and settings.view ~= "list" then settings.view = "grid" end
    if not LibraryModel.STATUS_FILTER_LABELS[settings.status] then settings.status = "all" end
    return settings
end

function Library:saveSettings()
    local copy = {}
    for key, value in pairs(self.settings) do copy[key] = value end
    self.plugin.config:set("library", copy)
end

function Library:cachePath()
    return DataStorage:getDataDir() .. "/cache/storyteller-library.json"
end

function Library:readCache()
    local file = io.open(self:cachePath(), "rb")
    if not file then return nil end
    local raw = file:read("*a")
    file:close()
    local ok, data = pcall(rapidjson.decode, raw)
    if not ok or type(data) ~= "table" or type(data.books) ~= "table" then return nil end
    local config = self.plugin.config
    if data.server_url ~= config:get("server_url") or data.user_id ~= config:get("user_id") then
        return nil
    end
    return data
end

function Library:writeCache(books, collections)
    local config = self.plugin.config
    local ok, encoded = pcall(rapidjson.encode, {
        server_url = config:get("server_url"),
        user_id = config:get("user_id"),
        saved_at = os.time(),
        books = books,
        collections = collections,
    })
    if not ok then return end
    require("libs/libkoreader-lfs").mkdir(DataStorage:getDataDir() .. "/cache")
    local temporary = self:cachePath() .. ".writing"
    local file = io.open(temporary, "wb")
    if not file then return end
    local written = file:write(encoded)
    file:close()
    if written then
        os.rename(temporary, self:cachePath())
    else
        os.remove(temporary)
    end
end

function Library:setData(books, collections)
    self.entries = LibraryModel.entries(books)
    self.collections = type(collections) == "table" and collections or {}
    self.loaded = true
    self:refreshDeviceState()
end

-- Which books already have an up-to-date download in the download folder.
function Library:refreshDeviceState()
    self.on_device = {}
    local downloader = self.plugin.downloader
    local dir = downloader:defaultDir()
    if type(dir) ~= "string" or dir == "" then return end
    local names = downloader:listDirNames(dir)
    for _, entry in ipairs(self.entries) do
        for _, format in ipairs({ "readaloud", "ebook" }) do
            if Models.isDownloadableRelation(entry.book, format) then
                local ok, path, state = pcall(downloader.findExisting, downloader, entry.book, format, dir, names)
                if ok and path and (state == "fresh" or state == "stale") then
                    self.on_device[entry.uuid] = path
                    break
                end
            end
        end
    end
end

function Library:isOnDevice(entry)
    return self.on_device ~= nil and self.on_device[entry.uuid] ~= nil
end

function Library:buildRows()
    local settings = self.settings
    local entries = LibraryModel.build(self.entries, {
        sort = settings.sort,
        descending = settings.descending,
        query = self.query,
        status = settings.status,
        hide_finished = settings.hide_finished,
        readaloud_only = settings.readaloud_only,
        collection = settings.collection,
        series = self.series_filter and self.series_filter.uuid,
        on_device_only = settings.on_device_only,
        is_on_device = function(entry) return self:isOnDevice(entry) end,
    })
    if settings.view == "list" then
        return LibraryModel.withHeadings(entries, settings.sort), #entries
    end
    return entries, #entries
end

function Library:collectionName(uuid)
    for _, collection in ipairs(self.collections) do
        if type(collection) == "table" and collection.uuid == uuid then
            return collection.name or _("Collection")
        end
    end
    return nil
end

function Library:subtitle(count)
    local parts = {
        count == 1 and _("1 book") or T(_("%1 books"), count),
        LibraryModel.SORT_LABELS[self.settings.sort] .. ", "
            .. directionLabel(self.settings.sort, self.settings.descending),
    }
    if self.query and self.query ~= "" then
        table.insert(parts, T(_("“%1”"), self.query))
    end
    if self.series_filter then
        table.insert(parts, self.series_filter.name)
    end
    local collection = self.settings.collection and self:collectionName(self.settings.collection)
    if collection then table.insert(parts, collection) end
    if self.settings.status ~= "all" then
        table.insert(parts, LibraryModel.STATUS_FILTER_LABELS[self.settings.status])
    end
    if self.settings.hide_finished then table.insert(parts, _("unread")) end
    if self.settings.readaloud_only then table.insert(parts, _("read-aloud")) end
    if self.settings.on_device_only then table.insert(parts, _("downloaded")) end
    if self.loading then table.insert(parts, _("updating…")) end
    return table.concat(parts, " · ")
end

function Library:hasFilters()
    local s = self.settings
    return (self.query and self.query ~= "") or self.series_filter ~= nil or s.collection ~= nil
        or s.status ~= "all" or s.hide_finished or s.readaloud_only or s.on_device_only
end

function Library:emptyText()
    if not self.loaded then
        return self.loading and _("Loading your Storyteller library…")
            or _("Your Storyteller library has not been loaded yet. Connect to Wi-Fi and tap Refresh in the menu.")
    end
    if #self.entries == 0 then
        return _("No downloadable books found on your Storyteller server.")
    end
    if self.settings.sort == "recent" and not self:hasFilters() then
        return _("No books have been read yet.")
    end
    return _("No books match. Open the menu at the top left to change the search or filters.")
end

-- Rebuilds the visible list; keep_page keeps the reader on the same page.
function Library:rebuild(keep_page)
    local menu = self.menu
    if not menu then return end
    local rows, count = self:buildRows()
    local page = menu.page
    menu.item_table = rows
    menu.page = keep_page and page or 1
    if menu.title_bar then
        menu.title_bar:setSubTitle(self:subtitle(count), true)
    end
    menu:updateItems(1)
end

function Library:open()
    local config = self.plugin.config
    config:repairAuthState()
    if not config:isLoggedIn() then
        UIManager:show(InfoMessage:new{ text = _("Link this device to Storyteller first, in the Storyteller menu.") })
        return
    end
    if self.menu then
        UIManager:close(self.menu)
        self.menu = nil
    end
    self.settings = self:loadSettings()
    self.query = nil
    self.series_filter = nil
    if not self.loaded then
        local cache = self:readCache()
        if cache then
            self:setData(cache.books, cache.collections)
        end
    else
        self:refreshDeviceState()
    end
    local rows, count = self:buildRows()
    local menu = LibraryMenu:new{
        library = self,
        title = _("Storyteller library"),
        subtitle = self:subtitle(count),
        item_table = rows,
        search_callback = function(text) self:applySearch(text) end,
    }
    menu.close_callback = function()
        UIManager:close(menu)
    end
    self.menu = menu
    UIManager:show(menu)
    -- With a saved library, update only if Wi-Fi is already on; never prompt.
    if self.loaded then
        if NetworkMgr:isConnected() then
            self:refresh(false)
        end
    else
        self:refresh(true)
    end
end

function Library:onMenuClosed(menu)
    local simpleui = package.loaded["screens/sui_storyteller"]
    if type(simpleui) == "table" and simpleui._instance == menu then
        simpleui._instance = nil
    end
    if self.menu == menu then
        self.menu = nil
        require("st_async"):cancel(self)
    end
end

function Library:menuGuard(menu)
    return function() return self.menu == menu end
end

function Library:refresh(prompt)
    local menu = self.menu
    if not menu or self.loading then return end
    local config = self.plugin.config
    local server_url, user_id = config:get("server_url"), config:get("user_id")
    local function finish(ok)
        self.loading = false
        if self.menu == menu then
            self:rebuild(true)
        end
        if not ok and self.menu == menu and not self.loaded then
            UIManager:show(InfoMessage:new{ text = _("Failed to load Storyteller library data.") })
        end
    end
    local function load()
        local books = self.plugin.api:listBooks()
        if not books.ok then
            self.plugin.log:warn("library_view_load_failed", { books = books.kind })
            finish(false)
            return
        end
        local collections = self.plugin.api:listCollections()
        if config:get("server_url") ~= server_url or config:get("user_id") ~= user_id then
            return
        end
        local collection_list = collections.ok and type(collections.data) == "table" and collections.data or {}
        self:setData(books.data, collection_list)
        self:writeCache(books.data, collection_list)
        finish(true)
    end
    self.loading = true
    if menu.title_bar then
        local _rows, count = self:buildRows()
        menu.title_bar:setSubTitle(self:subtitle(count))
    end
    local options = { owner = self, key = "library", guard = self:menuGuard(menu) }
    local started
    if prompt then
        self.plugin.api:whenConnected(load, options)
        started = true
    else
        started = self.plugin.api:run(load, options)
    end
    if not started then
        self.loading = false
    end
end

function Library:onPageShown()
    local menu = self.menu
    if not menu then return end
    local entries = menu:currentEntries()
    if #entries == 0 or not NetworkMgr:isConnected() then return end
    -- Let the page draw first; then fetch what is missing and redraw it.
    UIManager:nextTick(function()
        if self.menu ~= menu then return end
        self.covers:fetch(entries, self, self:menuGuard(menu), function(fetched)
            if fetched > 0 and self.menu == menu then
                for _, entry in ipairs(entries) do entry._cover_path = nil end
                menu:updateItems(1, true)
            end
        end)
    end)
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

function Library:openBook(entry, format)
    self.plugin.downloader:selectAndOpen(entry.book, format, { direct = true })
end

function Library:bookDetails(entry)
    local lines = { entry.title }
    local function add(label, value)
        if value and value ~= "" then
            table.insert(lines, label .. ": " .. value)
        end
    end
    add(_("Author"), entry.authors)
    add(_("Narrator"), entry.narrators)
    add(_("Series"), entry.series_label)
    add(_("Tags"), #entry.tags > 0 and table.concat(entry.tags, ", ") or nil)
    add(_("Status"), entry.status and LibraryModel.STATUS_FILTER_LABELS[entry.status] or _("To read"))
    add(_("Progress"), entry.progress and (tostring(math.floor(entry.progress * 100 + 0.5)) .. "%") or nil)
    if entry.read_ts > 0 then add(_("Last read"), Models.formatTimestamp(entry.read_ts)) end
    if entry.created > 0 then add(_("Added"), os.date("%Y-%m-%d", entry.created)) end
    local formats = {}
    if entry.ebook then table.insert(formats, _("ebook")) end
    if entry.readaloud then table.insert(formats, _("read-aloud")) end
    if entry.audiobook then table.insert(formats, _("audiobook")) end
    add(_("Formats"), table.concat(formats, ", "))
    add(_("On this device"), self.on_device and self.on_device[entry.uuid])
    UIManager:show(TextViewer:new{
        title = entry.title,
        text = table.concat(lines, "\n"),
    })
end

function Library:showBookMenu(entry)
    local dialog
    local buttons = {
        {{
            text = self:isOnDevice(entry) and _("Open") or _("Download and open"),
            callback = function()
                UIManager:close(dialog)
                self:openBook(entry)
            end,
        }},
    }
    if entry.readaloud and entry.ebook then
        table.insert(buttons, {
            {
                text = _("Read-aloud version"),
                callback = function()
                    UIManager:close(dialog)
                    self:openBook(entry, "readaloud")
                end,
            },
            {
                text = _("Ebook version"),
                callback = function()
                    UIManager:close(dialog)
                    self:openBook(entry, "ebook")
                end,
            },
        })
    end
    local more = {
        {
            text = _("Details"),
            callback = function()
                UIManager:close(dialog)
                self:bookDetails(entry)
            end,
        },
    }
    if entry.series_uuid then
        table.insert(more, {
            text = _("Show series"),
            callback = function()
                UIManager:close(dialog)
                self.series_filter = { uuid = entry.series_uuid, name = entry.series_name }
                self.settings.sort = "series"
                self.settings.descending = false
                self:rebuild()
            end,
        })
    end
    table.insert(buttons, more)
    dialog = ButtonDialog:new{
        title = entry.authors and (entry.title .. "\n" .. entry.authors) or entry.title,
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function Library:applySearch(text)
    text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    self.query = text ~= "" and text or nil
    self:rebuild()
end

function Library:showSearch()
    local dialog
    dialog = InputDialog:new{
        title = _("Search title, author, narrator, series or tag"),
        input = self.query or "",
        buttons = {{
            {
                text = _("Clear"),
                callback = function()
                    UIManager:close(dialog)
                    self:applySearch("")
                end,
            },
            {
                text = _("Search"),
                is_enter_default = true,
                callback = function()
                    local text = dialog:getInputText()
                    UIManager:close(dialog)
                    self:applySearch(text)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Library:change(apply)
    apply(self.settings)
    self:saveSettings()
    self:rebuild()
end

function Library:showSortMenu()
    local dialog
    local buttons = {}
    for _, sort in ipairs(LibraryModel.SORTS) do
        table.insert(buttons, {{
            text = checked(LibraryModel.SORT_LABELS[sort], self.settings.sort == sort),
            callback = function()
                UIManager:close(dialog)
                self:change(function(s)
                    if s.sort == sort then
                        s.descending = not s.descending
                    else
                        s.sort = sort
                        s.descending = LibraryModel.DEFAULT_DESCENDING[sort] == true
                    end
                end)
            end,
        }})
    end
    dialog = ButtonDialog:new{ title = _("Sort by"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function Library:showStatusMenu()
    local dialog
    local buttons = {}
    for _, status in ipairs(LibraryModel.STATUS_FILTERS) do
        table.insert(buttons, {{
            text = checked(LibraryModel.STATUS_FILTER_LABELS[status], self.settings.status == status),
            callback = function()
                UIManager:close(dialog)
                self:change(function(s) s.status = status end)
            end,
        }})
    end
    dialog = ButtonDialog:new{ title = _("Show"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function Library:showCollectionMenu()
    local dialog
    local buttons = {{{
        text = checked(_("All books"), self.settings.collection == nil),
        callback = function()
            UIManager:close(dialog)
            self:change(function(s) s.collection = nil end)
        end,
    }}}
    local collections = {}
    for _, collection in ipairs(self.collections) do
        if type(collection) == "table" and collection.uuid then table.insert(collections, collection) end
    end
    table.sort(collections, function(a, b)
        return string.lower(a.name or "") < string.lower(b.name or "")
    end)
    for _, collection in ipairs(collections) do
        table.insert(buttons, {{
            text = checked(collection.name or _("Collection"), self.settings.collection == collection.uuid),
            callback = function()
                UIManager:close(dialog)
                self:change(function(s) s.collection = collection.uuid end)
            end,
        }})
    end
    dialog = ButtonDialog:new{
        title = _("Collection"),
        title_align = "center",
        buttons = buttons,
        rows_per_page = 8,
    }
    UIManager:show(dialog)
end

function Library:clearFilters()
    self.query = nil
    self.series_filter = nil
    self:change(function(s)
        s.status = "all"
        s.collection = nil
        s.hide_finished = false
        s.readaloud_only = false
        s.on_device_only = false
    end)
end

function Library:showOptions()
    local dialog
    local s = self.settings
    local function act(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local collection = s.collection and self:collectionName(s.collection)
    local buttons = {
        {
            { text = _("Search…"), callback = act(function() self:showSearch() end) },
            { text = _("Refresh"), callback = act(function() self:refresh(true) end) },
        },
        {
            { text = checked(_("Grid"), s.view == "grid"),
              callback = act(function() self:change(function(x) x.view = "grid" end) end) },
            { text = checked(_("List"), s.view == "list"),
              callback = act(function() self:change(function(x) x.view = "list" end) end) },
        },
        {
            { text = T(_("Sort: %1"), LibraryModel.SORT_LABELS[s.sort]),
              callback = act(function() self:showSortMenu() end) },
            { text = (directionLabel(s.sort, s.descending):gsub("^%l", string.upper)),
              callback = act(function() self:change(function(x) x.descending = not x.descending end) end) },
        },
        {
            { text = T(_("Show: %1"), LibraryModel.STATUS_FILTER_LABELS[s.status]),
              callback = act(function() self:showStatusMenu() end) },
            { text = T(_("Collection: %1"), collection or _("all")),
              callback = act(function() self:showCollectionMenu() end) },
        },
        {
            { text = checked(_("Hide read books"), s.hide_finished),
              callback = act(function() self:change(function(x) x.hide_finished = not x.hide_finished end) end) },
            { text = checked(_("Downloaded only"), s.on_device_only),
              callback = act(function() self:change(function(x) x.on_device_only = not x.on_device_only end) end) },
        },
        {
            { text = checked(_("Read-aloud only"), s.readaloud_only),
              callback = act(function() self:change(function(x) x.readaloud_only = not x.readaloud_only end) end) },
            { text = _("Clear filters"), enabled = self:hasFilters() and true or false,
              callback = act(function() self:clearFilters() end) },
        },
        {
            { text = _("Classic list"), callback = act(function()
                if self.menu then self.menu:onCloseAllMenus() end
                self.plugin.browser:open()
            end) },
            { text = _("Close"), callback = act(function()
                if self.menu then self.menu:onCloseAllMenus() end
            end) },
        },
    }
    dialog = ButtonDialog:new{
        title = _("Storyteller library"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

Library.LibraryMenu = LibraryMenu

return Library
