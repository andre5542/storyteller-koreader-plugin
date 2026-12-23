-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Browse books tests: which choices leave the window open. Plain Lua 5.1 or
-- LuaJIT with small fakes, no KOReader needed:
--   lua tests/browser.lua
package.path = './?.lua;' .. package.path
package.loaded['socket'] = package.loaded['socket'] or { gettime = os.time }

local shown, ticks, cancelled = {}, {}, 0
local UIManager = {}
function UIManager:show(widget) table.insert(shown, widget) end
function UIManager:close(widget)
    for i = #shown, 1, -1 do
        if shown[i] == widget then
            table.remove(shown, i)
            if widget.onCloseWidget then widget:onCloseWidget() end
        end
    end
end
function UIManager:nextTick(fn) table.insert(ticks, fn) end
local function drain()
    while #ticks > 0 do table.remove(ticks, 1)() end
end

-- The parts of KOReader's Menu that decide when it closes, as in
-- frontend/ui/widget/menu.lua of v2026.07: close_callback runs after every
-- choice as well as when the menu is closed.
local Menu = {}
Menu.__index = Menu
function Menu:extend(o)
    o = o or {}
    o.__index = o
    return setmetatable(o, self)
end
function Menu:new(o) return setmetatable(o or {}, self) end
function Menu:switchItemTable(title, items) self.title, self.item_table = title, items end
function Menu:onMenuSelect(item)
    if item.select_enabled == false then return true end
    if item.callback then item.callback() end
    if self.close_callback then self.close_callback() end
    return true
end
function Menu:onCloseAllMenus()
    UIManager:close(self)
    if self.close_callback then self.close_callback() end
    return true
end
function Menu:onCloseWidget() self.freed = true end

package.loaded['ui/uimanager'] = UIManager
package.loaded['ui/widget/menu'] = Menu
package.loaded['ui/widget/infomessage'] = Menu
package.loaded['st_async'] = { cancel = function() cancelled = cancelled + 1 end }

local Browser = require('st_browser')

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

local function book(uuid, title, extra)
    local b = { uuid = uuid, title = title, authors = {}, ebook = { uuid = 'asset-' .. uuid, filepath = '/x.epub' } }
    for k, v in pairs(extra or {}) do b[k] = v end
    return b
end

local opened
local function open()
    shown, ticks, cancelled, opened = {}, {}, 0, nil
    local plugin = {
        config = { get = function() return 'same' end },
        log = { warn = function() end },
        downloader = { selectAndOpen = function(_, b) opened = b.uuid end },
        api = {
            whenConnected = function(_, fn) fn() end,
            listBooks = function() return { ok = true, data = {
                book('one', 'First', { status = { name = 'Reading' }, series = { { uuid = 's', position = 1 } } }),
                book('two', 'Second', { collections = { { uuid = 'c' } } }),
            } } end,
            listCollections = function() return { ok = true, data = { { uuid = 'c', name = 'Shelf' } } } end,
            listSeries = function() return { ok = true, data = { { uuid = 's', name = 'Saga' } } } end,
        },
    }
    local browser = Browser:new(plugin)
    browser:open()
    return browser, shown[1]
end

local function row(menu, text)
    for _, item in ipairs(menu.item_table) do
        if item.text == text then return item end
    end
    error('no row "' .. text .. '" in "' .. tostring(menu.title) .. '"')
end

test('every list on the first page opens in the same window', function()
    for _, name in ipairs({ 'Currently Reading', 'Recently Added', 'All books', 'Collections', 'Series' }) do
        local _, menu = open()
        menu:onMenuSelect(row(menu, name))
        eq(shown[1], menu, name .. ' window')
        eq(menu.title, name, 'title')
        menu:onMenuSelect(row(menu, 'Back'))
        eq(shown[1], menu, 'window after Back')
        eq(menu.title, 'Storyteller', 'title after Back')
    end
end)

test('a book can be reached through its series and its collection', function()
    for _, path in ipairs({ { 'Series', 'Saga', 'First', 'one' }, { 'Collections', 'Shelf', 'Second', 'two' } }) do
        local _, menu = open()
        for i = 1, 3 do menu:onMenuSelect(row(menu, path[i])) end
        eq(opened, path[4], 'opened book')
    end
end)

test('the window stays while a download is offered, and goes when the book opens', function()
    local browser, menu = open()
    menu:onMenuSelect(row(menu, 'All books'))
    menu:onMenuSelect(row(menu, 'First'))
    eq(shown[1], menu, 'window behind the question')
    menu:onShowingReader()
    drain()
    eq(#shown, 0, 'windows left')
    eq(browser.menu, nil, 'browser menu')
end)

test('closing the window stops what it was loading, once', function()
    local browser, menu = open()
    menu:onCloseAllMenus()
    eq(#shown, 0, 'windows left')
    eq(browser.menu, nil, 'browser menu')
    eq(cancelled, 1, 'cancelled')
    eq(menu.freed, true, 'freed by KOReader')
end)

test('a greyed row does nothing', function()
    local _, menu = open()
    local called = false
    menu:onMenuSelect({ select_enabled = false, callback = function() called = true end })
    eq(called, false, 'called')
    eq(shown[1], menu, 'window')
end)
