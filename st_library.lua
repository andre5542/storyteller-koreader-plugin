-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A library screen modelled on CrossPoint/CrossInk's Library: the books on
-- the device as a grid of covers (or a list with group headings), with
-- CrossPoint's seven sorts, search and filters. It works offline. Books
-- downloaded from Storyteller get Storyteller's details (series, tags,
-- read-aloud), and Storyteller books not on the device can be shown too.
-- Covers and details come from KOReader's own cache (the Cover browser
-- plugin), which reads new books in the background.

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
    readaloud_only = false,
    storyteller_only = false,
    include_remote = false,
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

-- Wraps a decoded image, scaled to fit the box, in a thin border.
local function framedImage(spec, max_w, max_h)
    local border = Size.border.thin
    spec.width = max_w - 2 * border
    spec.height = max_h - 2 * border
    spec.scale_factor = 0
    local widget = ImageWidget:new(spec)
    widget:getSize() -- decode and scale now, so a bad image fails here
    -- Re-wrap the scaled bitmap with no box around it, so the border hugs
    -- the cover. The new widget owns (and frees) the bitmap.
    local bb = widget._bb
    widget._bb = nil
    local image = ImageWidget:new{ image = bb }
    local size = image:getSize()
    return FrameContainer:new{
        bordersize = border,
        padding = 0,
        margin = 0,
        image,
    }, size.w + 2 * border, size.h + 2 * border
end

-- Returns the cover widget and its size: the book's own cover from KOReader's
-- cover cache for a book on the device, else Storyteller's, else a plain one.
local function coverWidget(library, entry, max_w, max_h, small)
    if entry.path then
        local bookinfo = library:bookInfo(entry.path, true, library:coverSpecs())
        if bookinfo and bookinfo.cover_bb then
            local ok, widget, w, h = pcall(framedImage, { image = bookinfo.cover_bb }, max_w, max_h)
            if ok and widget then
                return widget, w, h
            end
            logger.warn("Storyteller library: unreadable cover for", entry.path, widget)
        end
    end
    local covers = library.covers
    local path = entry.uuid and covers:cached(entry)
    if path then
        local ok, widget, w, h = pcall(framedImage, { file = path, file_do_cache = false }, max_w, max_h)
        if ok and widget then
            return widget, w, h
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
-- Grid cell: a cover, and under it the progress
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
    local cover, cover_w, cover_h = coverWidget(library, self.entry, box_w, box_h, false)
    self.cover_rect = {
        x = math.floor((box_w - cover_w) / 2),
        y = math.floor((box_h - cover_h) / 2),
        w = cover_w,
        h = cover_h,
    }
    local footer = HorizontalGroup:new{ align = "center" }
    local progress = LibraryModel.progressText(self.entry)
    if self.entry.remote then
        progress = _("Not downloaded")
    end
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
    local cover = coverWidget(library, entry, cover_box_w, cover_box_h, true)
    local text_w = self.width - cover_box_w - 3 * pad

    local details = {}
    local progress = LibraryModel.progressText(entry)
    if progress then table.insert(details, progress) end
    if entry.readaloud then table.insert(details, _("Read-aloud")) end
    if entry.remote then
        table.insert(details, _("Not downloaded"))
    elseif entry.storyteller then
        table.insert(details, _("Storyteller"))
    end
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

-- Folders deeper than this under the home folder are not searched for books.
local MAX_SCAN_DEPTH = 6
-- How often to look for book details while KOReader reads them in the background.
local EXTRACT_POLL_SECONDS = 3

function Library:new(plugin)
    local obj = {
        plugin = plugin,
        covers = Covers:new(plugin),
        entries = {},
        server_books = nil,
        collections = {},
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

---------------------------------------------------------------------------
-- Books on the device
---------------------------------------------------------------------------

-- KOReader's cover and metadata cache (the Cover browser plugin), if enabled.
function Library:bookInfoManager()
    if self._bim == nil then
        local ok, bim = pcall(require, "bookinfomanager")
        self._bim = ok and type(bim) == "table" and bim.getBookInfo and bim or false
    end
    return self._bim or nil
end

-- What KOReader has read from the book itself, or nil if not yet read.
-- With cover_specs, a cover cached smaller than needed counts as missing.
function Library:bookInfo(path, with_cover, cover_specs)
    local bim = self:bookInfoManager()
    if not bim then return nil end
    local ok, info = pcall(bim.getBookInfo, bim, path, with_cover)
    if not ok or type(info) ~= "table" then
        if with_cover then self:wantDetails(path, cover_specs) end
        return nil
    end
    if with_cover then
        if self:coverNeeded(info) then
            if info.cover_bb then info.cover_bb:free() end
            info.cover_bb = nil
            self:wantDetails(path, cover_specs)
        end
    end
    return info
end

-- True when KOReader has not read a book's cover yet, or keeps it smaller
-- than the grid needs.
function Library:coverNeeded(info)
    if not info.cover_fetched then return true end
    if not info.has_cover then return false end
    local bim = self:bookInfoManager()
    local ok, invalid = pcall(bim.isCachedCoverInvalid, info, self:coverSpecs())
    return ok and invalid and true or false
end

function Library:wantDetails(path, cover_specs)
    -- Ask once per file and session, so a book KOReader cannot read is not
    -- asked for again and again.
    self.tried = self.tried or {}
    if self.tried[path] then return end
    self.wanted = self.wanted or {}
    if not self.wanted[path] then
        self.wanted[path] = cover_specs or self:coverSpecs()
        table.insert(self.wanted, path)
    end
end

-- Cover size kept in KOReader's cache: a grid cell in portrait, the largest
-- the view draws. The same size is asked for and checked, so a cached cover
-- is never taken for too small and read again.
function Library:coverSpecs()
    if not self._cover_specs then
        local w = math.min(Screen:getWidth(), Screen:getHeight())
        local h = math.max(Screen:getWidth(), Screen:getHeight())
        self._cover_specs = {
            max_cover_w = math.floor(w / 3),
            max_cover_h = math.floor(h / 3),
        }
    end
    return self._cover_specs
end

-- Book files under the home folder and the Storyteller download folder.
function Library:scanFiles()
    local lfs = require("libs/libkoreader-lfs")
    local ok_reg, DocumentRegistry = pcall(require, "document/documentregistry")
    local roots = {}
    local seen_roots = {}
    local function addRoot(dir)
        if type(dir) == "string" and dir ~= "" and not seen_roots[dir]
                and lfs.attributes(dir, "mode") == "directory" then
            seen_roots[dir] = true
            table.insert(roots, dir)
        end
    end
    addRoot(G_reader_settings:readSetting("home_dir"))
    addRoot(self.plugin.config:get("download_dir"))
    if #roots == 0 then
        addRoot(require("apps/filemanager/filemanagerutil").getDefaultDir())
    end
    local files, seen = {}, {}
    local function walk(dir, depth)
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".." and name:sub(1, 1) ~= "." then
                local path = dir .. "/" .. name
                local attributes = lfs.attributes(path)
                if attributes and attributes.mode == "directory" then
                    if depth < MAX_SCAN_DEPTH and not name:match("%.sdr$") then
                        walk(path, depth + 1)
                    end
                elseif attributes and attributes.mode == "file" and not seen[path]
                        and not name:match("%.storyteller%.tmp$")
                        and (not ok_reg or DocumentRegistry:hasProvider(path)) then
                    seen[path] = true
                    table.insert(files, {
                        path = path,
                        filename = name,
                        mtime = attributes.modification,
                    })
                end
            end
        end
    end
    for _, root in ipairs(roots) do
        walk(root, 1)
    end
    return files
end

local function splitLines(text)
    local list = {}
    if type(text) ~= "string" then return list end
    for line in text:gmatch("[^\n]+") do
        table.insert(list, line)
    end
    return list
end

-- KOReader's own reading status and progress for a file.
local function readingState(path)
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and BookList and BookList.getBookInfo then
        local okinfo, info = pcall(BookList.getBookInfo, path)
        if okinfo and type(info) == "table" then
            if not info.been_opened then return "new" end
            return info.status or "reading", info.percent_finished
        end
    end
    local DocSettings = require("docsettings")
    if not DocSettings:hasSidecarFile(path) then return "new" end
    local settings = DocSettings:open(path)
    local summary = settings:readSetting("summary")
    return summary and summary.status or "reading", settings:readSetting("percent_finished")
end

local function historyTimes()
    local times = {}
    local ok, ReadHistory = pcall(require, "readhistory")
    if ok and type(ReadHistory) == "table" and type(ReadHistory.hist) == "table" then
        for _, item in ipairs(ReadHistory.hist) do
            if type(item) == "table" and item.file and item.time then
                times[item.file] = item.time
            end
        end
    end
    return times
end

-- Builds the entries: every book file on the device, with Storyteller's
-- details for books downloaded from it, then Storyteller books that are not
-- on the device (shown only when asked for).
function Library:loadEntries()
    local Sidecar = require("st_sidecar")
    local config = self.plugin.config
    local server_url, user_id = config:get("server_url"), config:get("user_id")
    local by_uuid = {}
    for _, book in ipairs(self.server_books or {}) do
        if type(book) == "table" and book.uuid then by_uuid[book.uuid] = book end
    end
    local history = historyTimes()
    local entries, local_uuids = {}, {}
    self.missing_details = 0
    for _, file in ipairs(self:scanFiles()) do
        local info = self:bookInfo(file.path, false)
        local meta
        if info and info.has_meta then
            meta = {
                title = info.title,
                authors = splitLines(info.authors),
                series = info.series,
                series_index = info.series_index,
                keywords = splitLines(info.keywords),
                language = info.language,
            }
        elseif not info and self:bookInfoManager() then
            self.missing_details = self.missing_details + 1
            self:wantDetails(file.path)
        end
        if info and not info.ignore_cover and self:coverNeeded(info) then
            self:wantDetails(file.path)
        end
        local status, percent = readingState(file.path)
        local record = {
            path = file.path,
            filename = file.filename,
            mtime = file.mtime,
            meta = meta,
            status = status,
            percent = percent,
            last_open = history[file.path],
        }
        local okside, sidecar = pcall(Sidecar.read, Sidecar, file.path)
        if okside and type(sidecar) == "table" and sidecar.book_uuid
                and sidecar.server_url == server_url and sidecar.user_id == user_id then
            record.format = sidecar.format
            record.server = by_uuid[sidecar.book_uuid]
            local pending = type(sidecar.pending_position) == "table" and sidecar.pending_position.timestamp
            record.synced = math.max(tonumber(sidecar.last_sync_timestamp) or 0, tonumber(pending) or 0)
            local_uuids[sidecar.book_uuid] = true
        end
        local okentry, entry = pcall(LibraryModel.localEntry, record)
        if okentry then
            table.insert(entries, entry)
        else
            logger.warn("Storyteller library: skipped", file.path, entry)
        end
    end
    for uuid, book in pairs(by_uuid) do
        if not local_uuids[uuid] and Models.hasDownloadableFormat(book) then
            table.insert(entries, LibraryModel.remoteEntry(book))
        end
    end
    self.entries = entries
end

-- Asks KOReader to read the details and covers of books it has not read
-- yet, in the background, and redraws as they come in.
function Library:extractWanted()
    local bim = self:bookInfoManager()
    local wanted = self.wanted
    if not bim or not wanted or #wanted == 0 or self.extracting then return end
    local files = {}
    self.tried = self.tried or {}
    for _, path in ipairs(wanted) do
        self.tried[path] = true
        table.insert(files, { filepath = path, cover_specs = wanted[path] })
    end
    self.wanted = nil
    local ok, launched = pcall(bim.extractInBackground, bim, files)
    if not ok or launched == false then return end
    self.extracting = true
    local menu = self.menu
    local function poll()
        if self.menu ~= menu then
            self.extracting = false
            return
        end
        local still = bim:isExtractingInBackground()
        if not still then self.extracting = false end
        self:loadEntries()
        self:rebuild(true)
        if still then
            UIManager:scheduleIn(EXTRACT_POLL_SECONDS, poll)
        else
            -- Books found missing while this batch ran.
            UIManager:nextTick(function() self:extractWanted() end)
        end
    end
    UIManager:scheduleIn(EXTRACT_POLL_SECONDS, poll)
end

---------------------------------------------------------------------------
-- Storyteller's list (optional: adds details and books not on the device)
---------------------------------------------------------------------------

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

function Library:linked()
    local config = self.plugin.config
    config:repairAuthState()
    return config:isLoggedIn()
end

-- Updates Storyteller's list in the background. It never turns Wi-Fi on by
-- itself; the menu's Refresh does.
function Library:refresh(prompt)
    local menu = self.menu
    if not menu or self.loading or not self:linked() then return end
    if not prompt and not NetworkMgr:isConnected() then return end
    local config = self.plugin.config
    local server_url, user_id = config:get("server_url"), config:get("user_id")
    local function finish(ok)
        self.loading = false
        if self.menu == menu then
            self:loadEntries()
            self:rebuild(true)
            if not ok and prompt then
                UIManager:show(InfoMessage:new{ text = _("Failed to load Storyteller library data.") })
            end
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
        self.server_books = books.data
        self.collections = collection_list
        self:writeCache(books.data, collection_list)
        finish(true)
    end
    self.loading = true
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
    self:updateSubtitle()
end

---------------------------------------------------------------------------
-- The view
---------------------------------------------------------------------------

function Library:buildRows()
    local settings = self.settings
    local entries = LibraryModel.build(self.entries, {
        sort = settings.sort,
        descending = settings.descending,
        query = self.query,
        status = settings.status,
        hide_finished = settings.hide_finished,
        readaloud_only = settings.readaloud_only,
        storyteller_only = settings.storyteller_only,
        include_remote = settings.include_remote,
        collection = settings.collection,
        series = self.series_filter and self.series_filter.key,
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
    if self.settings.storyteller_only then table.insert(parts, _("Storyteller")) end
    if self.settings.include_remote then table.insert(parts, _("with books not downloaded")) end
    if self.loading then table.insert(parts, _("updating…")) end
    if self.extracting or (self.wanted and #self.wanted > 0) then
        table.insert(parts, _("reading book details…"))
    end
    return table.concat(parts, " · ")
end

function Library:updateSubtitle()
    local menu = self.menu
    if menu and menu.title_bar then
        local _rows, count = self:buildRows()
        menu.title_bar:setSubTitle(self:subtitle(count))
    end
end

function Library:hasFilters()
    local s = self.settings
    return (self.query and self.query ~= "") or self.series_filter ~= nil or s.collection ~= nil
        or s.status ~= "all" or s.hide_finished or s.readaloud_only or s.storyteller_only
        or s.include_remote
end

function Library:emptyText()
    if #self.entries == 0 then
        return _("No books found in your home folder.")
    end
    if self.settings.sort == "recent" and not self:hasFilters() then
        return _("No books have been read yet.")
    end
    return _("No books match. Open the menu at the top left to change the search or filters.")
end

-- Rebuilds the visible list; keep_page keeps the same page.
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
    if self.menu then
        UIManager:close(self.menu)
        self.menu = nil
    end
    self.settings = self:loadSettings()
    self.query = nil
    self.series_filter = nil
    if self.server_books == nil and self:linked() then
        local cache = self:readCache()
        if cache then
            self.server_books = cache.books
            self.collections = type(cache.collections) == "table" and cache.collections or {}
        end
    end
    self:loadEntries()
    local rows, count = self:buildRows()
    local menu = LibraryMenu:new{
        library = self,
        title = _("Library"),
        subtitle = self:subtitle(count),
        item_table = rows,
        search_callback = function(text) self:applySearch(text) end,
    }
    menu.close_callback = function()
        UIManager:close(menu)
    end
    self.menu = menu
    UIManager:show(menu)
    -- Storyteller's details come from the copy kept on the device; update it
    -- only when Wi-Fi is already on.
    self:refresh(false)
end

function Library:onMenuClosed(menu)
    if self.menu == menu then
        self.menu = nil
        self.extracting = false
        require("st_async"):cancel(self)
    end
end

function Library:menuGuard(menu)
    return function() return self.menu == menu end
end

-- After a page is drawn: read details KOReader lacks, and fetch Storyteller
-- covers for books that have none of their own.
function Library:onPageShown()
    local menu = self.menu
    if not menu then return end
    UIManager:nextTick(function()
        if self.menu ~= menu then return end
        self:extractWanted()
        if not self:linked() or not NetworkMgr:isConnected() then return end
        local need = {}
        for _, entry in ipairs(menu:currentEntries()) do
            if entry.uuid and (entry.remote or not self:hasOwnCover(entry)) then
                table.insert(need, entry)
            end
        end
        if #need == 0 then return end
        self.covers:fetch(need, self, self:menuGuard(menu), function(fetched)
            if fetched > 0 and self.menu == menu then
                for _, entry in ipairs(need) do entry._cover_path = nil end
                menu:updateItems(1, true)
            end
        end)
    end)
end

function Library:hasOwnCover(entry)
    if not entry.path then return false end
    local info = self:bookInfo(entry.path, false)
    return info ~= nil and (info.has_cover and true or not info.cover_fetched)
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

function Library:openBook(entry, format)
    if entry.path and not format then
        require("apps/reader/readerui"):showReader(entry.path)
        return
    end
    if entry.book then
        self.plugin.downloader:selectAndOpen(entry.book, format, { direct = true })
    end
end

function Library:showBookMenu(entry)
    local dialog
    local function close() UIManager:close(dialog) end
    local buttons = {
        {{
            text = entry.remote and _("Download and open") or _("Open"),
            callback = function()
                close()
                self:openBook(entry)
            end,
        }},
    }
    if entry.book and Models.isDownloadableRelation(entry.book, "readaloud")
            and Models.isDownloadableRelation(entry.book, "ebook") then
        table.insert(buttons, {
            {
                text = checked(_("Read-aloud version"), entry.path ~= nil and entry.readaloud),
                callback = function()
                    close()
                    self:openBook(entry, "readaloud")
                end,
            },
            {
                text = checked(_("Ebook version"), entry.path ~= nil and not entry.readaloud),
                callback = function()
                    close()
                    self:openBook(entry, "ebook")
                end,
            },
        })
    end
    if entry.path then
        local ok, filemanagerutil = pcall(require, "apps/filemanager/filemanagerutil")
        if ok and filemanagerutil.genStatusButtonsRow then
            table.insert(buttons, filemanagerutil.genStatusButtonsRow(entry.path, function()
                close()
                self:loadEntries()
                self:rebuild(true)
            end))
        end
    end
    local more = {}
    if entry.path then
        local ok, filemanagerutil = pcall(require, "apps/filemanager/filemanagerutil")
        if ok and filemanagerutil.genBookInformationButton then
            table.insert(more, filemanagerutil.genBookInformationButton(entry.path, nil, close))
        end
    end
    if entry.series_key then
        table.insert(more, {
            text = _("Show series"),
            callback = function()
                close()
                self.series_filter = { key = entry.series_key, name = entry.series_name }
                self.settings.sort = "series"
                self.settings.descending = false
                self:rebuild()
            end,
        })
    end
    if #more > 0 then table.insert(buttons, more) end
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
        title = _("Storyteller collection"),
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
        s.storyteller_only = false
        s.include_remote = false
    end)
end

function Library:showOptions()
    local dialog
    local s = self.settings
    local linked = self:linked()
    local function act(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local function toggle(key)
        return act(function() self:change(function(x) x[key] = not x[key] end) end)
    end
    local collection = s.collection and self:collectionName(s.collection)
    local buttons = {
        {
            { text = _("Search…"), callback = act(function() self:showSearch() end) },
            { text = _("Refresh"), callback = act(function()
                self:loadEntries()
                self:rebuild(true)
                self:refresh(true)
            end) },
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
            { text = checked(_("Hide read books"), s.hide_finished), callback = toggle("hide_finished") },
        },
    }
    if linked then
        table.insert(buttons, {
            { text = checked(_("Storyteller books only"), s.storyteller_only), callback = toggle("storyteller_only") },
            { text = checked(_("Read-aloud only"), s.readaloud_only), callback = toggle("readaloud_only") },
        })
        table.insert(buttons, {
            { text = T(_("Collection: %1"), collection or _("all")),
              callback = act(function() self:showCollectionMenu() end) },
            { text = checked(_("Books not downloaded"), s.include_remote), callback = toggle("include_remote") },
        })
    end
    table.insert(buttons, {
        { text = _("Clear filters"), enabled = self:hasFilters() and true or false,
          callback = act(function() self:clearFilters() end) },
        { text = _("Close"), callback = act(function()
            if self.menu then self.menu:onCloseAllMenus() end
        end) },
    })
    dialog = ButtonDialog:new{
        title = _("Library"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

Library.LibraryMenu = LibraryMenu

return Library
