-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Setting up the Readeck plugin. Plain Lua 5.1 or LuaJIT, no KOReader needed:
--   lua tests/readeck_setup.lua
-- Readeck's server, KOReader's settings files and folders are small fakes.
-- What the fake server answers was taken from Readeck 0.23.6.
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
local function has(text, part)
    assert(type(text) == 'string' and text:find(part, 1, true), tostring(text) .. ' lacks: ' .. part)
end

-- KOReader -------------------------------------------------------------------
local folders, files = {}, {}
local lfs = {
    attributes = function(path) return folders[path] and 'directory' or nil end,
    dir = function(path)
        local list, i = { '.', '..' }, 0
        for _, name in ipairs(folders[path]) do list[#list + 1] = name end
        return function() i = i + 1 return list[i] end
    end,
}
package.loaded['libs/libkoreader-lfs'] = lfs
package.loaded['util'] = { makePath = function(path) if not path:find('read-only', 1, true) then folders[path] = {} end end }
package.loaded['datastorage'] = { getSettingsDir = function() return 'settings' end, getDataDir = function() return 'data' end }
local disk_full = false
package.loaded['luasettings'] = { open = function(_, path)
    local data = {}
    for key, value in pairs(files[path] or {}) do
        data[key] = {}
        for k, v in pairs(value) do data[key][k] = v end
    end
    return {
        data = data,
        readSetting = function(_, key, default)
            if data[key] == nil then data[key] = default end
            return data[key]
        end,
        saveSetting = function(_, key, value) data[key] = value end,
        flush = function() if not disk_full then files[path] = data end end,
    }
end }
package.loaded['socket'] = {}
package.loaded['st_storage'] = { write = function() return true end }
package.loaded['ltn12'] = { source = { string = function(text) return text end } }
package.loaded['socketutil'] = { set_timeout = function() end, reset_timeout = function() end }
local json = {}
package.loaded['rapidjson'] = { decode = function(text) return json[text] or error('not JSON') end }

-- Readeck --------------------------------------------------------------------
local SERVER = 'http://192.168.1.20:8000'
json.info = { version = { canonical = '0.23.6' }, features = { 'oauth' } }
json.old_info = { version = { canonical = '0.20.0' }, features = {} }
json.client = { client_id = 'client-1' }
json.device = { device_code = 'device-1', user_code = 'ABCDEFGH', verification_uri = SERVER .. '/device',
    verification_uri_complete = SERVER .. '/device?user_code=ABCDEFGH', interval = 5, expires_in = 300 }
json.token = { access_token = 'token-1', token_type = 'Bearer' }
json.pending = { error = 'authorization_pending' }
json.denied = { error = 'access_denied' }
json.expired = { error = 'expired_token' }
local COOKIE = 'sxid=abc=; Path=/; HttpOnly; SameSite=Lax'
local requests, answers
local function readeck(changed)
    requests = {}
    answers = {
        ['/api/info'] = { 200, 'info' },
        ['/api/oauth/client'] = { 201, 'client' },
        ['/api/oauth/device'] = { 200, 'device' },
        ['/login'] = { 303, '', { location = SERVER .. '/', ['set-cookie'] = COOKIE } },
        ['/device'] = { 303, '', { location = SERVER .. '/device' } },
        ['/api/oauth/token'] = { 201, 'token' },
    }
    for path, answer in pairs(changed or {}) do answers[path] = answer end
end
local function request(args)
    assert(args.redirect == false, 'redirects are not followed')
    table.insert(requests, args)
    local answer = answers[args.url:sub(#SERVER + 1)]
    if not answer or answer.lost then return nil, 'connection refused' end
    args.sink(answer[2])
    args.sink(nil)
    return 1, answer[1], answer[3] or {}
end
package.loaded['socket.http'] = { request = request }
package.loaded['ssl.https'] = { request = function() error('not over https here') end }
local function paths()
    local list = {}
    for _, sent in ipairs(requests) do list[#list + 1] = sent.url:sub(#SERVER + 1) end
    return table.concat(list, ' ')
end

local Config = require('st_config')
local Setup = require('st_readeck_setup')

test("the address is Storyteller's machine with Readeck's port", function()
    eq(Setup.addressBeside('http://192.168.1.20:8001'), SERVER)
    eq(Setup.addressBeside('http://storyteller.local'), 'http://storyteller.local:8000')
    eq(Setup.addressBeside('https://books.example.com:8443/storyteller'), 'http://books.example.com:8000')
    eq(Setup.addressBeside('http://me:secret@192.168.1.20:8001'), SERVER, 'without the name and password')
    eq(Setup.addressBeside('http://[fd00::1]:8001'), 'http://[fd00::1]:8000')
    eq(Setup.addressBeside(nil), nil)
    eq(Setup.addressBeside(''), nil)
end)

test('a typed address is tidied or refused', function()
    eq(Setup.cleanAddress(Config, ' 192.168.1.20:8000/ '), SERVER)
    eq(Setup.cleanAddress(Config, SERVER .. '/api'), SERVER)
    eq(Setup.cleanAddress(Config, SERVER .. '/api/'), SERVER)
    eq(Setup.cleanAddress(Config, 'https://read.example.com/readeck'), 'https://read.example.com/readeck')
    eq(Setup.cleanAddress(Config, ''), nil)
    eq(Setup.cleanAddress(Config, 'http://'), nil)
    eq(Setup.cleanAddress(Config, 'ftp://192.168.1.20'), nil)
    eq(Setup.cleanAddress(Config, 'my server'), nil)
end)

test('only a Readeck that can sign apps in is taken for one', function()
    readeck()
    local found = Setup.check(SERVER)
    eq(found.result, 'found')
    has(Setup.notice(found), 'Readeck 0.23.6 answers')
    readeck{ ['/api/info'] = { lost = true } }
    eq(Setup.check(SERVER).result, 'no_answer')
    has(Setup.notice(Setup.check(SERVER)), 'port is 8000')
    for _, answer in ipairs{ { 200, 'old_info' }, { 200, '<html>' }, { 404, '' }, { 302, '', { location = '/x' } } } do
        readeck{ ['/api/info'] = answer }
        eq(Setup.check(SERVER).result, 'not_readeck')
    end
end)

test('a name and a password give a token', function()
    readeck()
    local answer = Setup.signIn(SERVER, 'reader', 'a b+c&d=é')
    eq(answer.result, 'signed_in')
    eq(answer.token, 'token-1')
    eq(answer.client_id, 'client-1')
    eq(paths(), '/api/info /api/oauth/client /api/oauth/device /login /device /api/oauth/token')
    eq(requests[4].source, 'username=reader&password=a%20b%2Bc%26d%3D%C3%A9')
    eq(requests[5].source, 'user_code=ABCDEFGH&granted=true')
    eq(requests[5].headers.Cookie, 'sxid=abc=')
    eq(requests[6].headers.Cookie, nil)
end)

test('the password goes to nothing but a Readeck', function()
    readeck{ ['/api/info'] = { 200, '<html>' } }
    eq(Setup.signIn(SERVER, 'reader', 'secret').result, 'not_readeck')
    eq(paths(), '/api/info')
end)

test('a refused password is told apart from a second step', function()
    readeck{ ['/login'] = { 401, '<html>' } }
    eq(Setup.signIn(SERVER, 'reader', 'wrong').result, 'refused')
    readeck{ ['/login'] = { 303, '', { location = SERVER .. '/login/mfa', ['set-cookie'] = COOKIE } } }
    local answer = Setup.signIn(SERVER, 'reader', 'right')
    eq(answer.result, 'needs_code')
    eq(answer.code.user_code, 'ABCDEFGH')
    readeck{ ['/device'] = { 303, '', { location = SERVER .. '/login' } } }
    eq(Setup.signIn(SERVER, 'reader', 'right').result, 'needs_code')
    readeck{ ['/login'] = { lost = true } }
    eq(Setup.signIn(SERVER, 'reader', 'right').result, 'no_answer')
end)

test('waiting for a code', function()
    local function collect(answer)
        readeck{ ['/api/oauth/token'] = answer }
        return Setup.collect(SERVER, { client_id = 'client-1', device_code = 'device-1' }).result
    end
    eq(collect{ 400, 'pending' }, 'waiting')
    eq(collect{ lost = true }, 'waiting', 'a lost answer is not a refusal')
    eq(collect{ 502, '' }, 'waiting')
    eq(collect{ 400, 'denied' }, 'declined')
    eq(collect{ 400, 'expired' }, 'expired')
    eq(collect{ 400, '' }, 'unexpected')
    eq(collect{ 201, 'token' }, 'signed_in')
end)

local function form(changed)
    local result = { first_time = true, server = SERVER, directory = '/books/Readeck', keep_finished = true, sync_progress = true }
    for key, value in pairs(changed or {}) do result[key] = value end
    return result
end
local SIGNED_IN = { result = 'signed_in', token = 'token-1', client_id = 'client-1', info = json.info }

test('a first setup is saved where Readeck looks for it', function()
    folders, files = {}, {}
    assert(Setup.save(Setup.changes(form(), SIGNED_IN, 1000)))
    local saved = files['settings/readeck.lua'].readeck
    eq(saved.server_url, SERVER)
    eq(saved.access_token, 'token-1')
    eq(saved.cached_server_url, SERVER)
    eq(saved.cached_auth_method, 'oauth')
    eq(saved.token_expiry, 1000 + 365 * 24 * 60 * 60)
    eq(saved.process_completion_on_sync, false)
    eq(saved.completion_action_sync_policy_version, 1, 'or Readeck turns the setting above on again')
    eq(saved.sync_reading_progress, true)
    assert(folders['/books/Readeck'], 'the folder is made')
    eq(Setup.current().configured, true)
end)

test('later changes leave every other setting', function()
    folders = { ['/books/Readeck'] = {} }
    files = { ['settings/readeck.lua'] = { readeck = { server_url = 'http://old', access_token = 'old', auth_token = 'api',
        directory = '/books/Readeck', articles_per_sync = 7, process_completion_on_sync = true } } }
    assert(Setup.save(Setup.changes(form{ first_time = false, saved_server = 'http://old' }, SIGNED_IN, 1000)))
    local saved = files['settings/readeck.lua'].readeck
    eq(saved.access_token, 'token-1')
    eq(saved.auth_token, '', 'an API token would be used instead of the sign-in')
    eq(saved.articles_per_sync, 7)
    eq(saved.process_completion_on_sync, true)
    eq(saved.sync_reading_progress, nil)
end)

test('a token never follows a changed address, and stays with the same one', function()
    eq(Setup.changes(form{ saved_server = 'http://old' }, nil, 1000).access_token, '')
    eq(Setup.changes(form{ saved_server = SERVER }, nil, 1000).access_token, nil)
end)

test('a running Readeck is changed too, or it would undo the change', function()
    folders, files = { ['/books/Readeck'] = {} }, { ['settings/readeck.lua'] = { readeck = {} } }
    local running = { server_url = 'http://old', articles_per_sync = 7 }
    function running:saveSettings()
        files['settings/readeck.lua'] = { readeck = { server_url = self.server_url, access_token = self.access_token,
            auth_token = self.auth_token, directory = self.directory, articles_per_sync = self.articles_per_sync } }
    end
    package.loaded['apps/filemanager/filemanager'] = { instance = { readeck = running } }
    assert(Setup.save(Setup.changes(form{ first_time = false, saved_server = 'http://old' }, SIGNED_IN, 1000)))
    eq(running.access_token, 'token-1')
    eq(files['settings/readeck.lua'].readeck.articles_per_sync, 7)
    package.loaded['apps/filemanager/filemanager'] = nil
end)

test('what could not be saved is reported', function()
    folders, files = { ['/books/Readeck'] = {} }, {}
    disk_full = true
    local ok, what = Setup.save(Setup.changes(form(), SIGNED_IN, 1000))
    disk_full = false
    eq(ok, false)
    eq(what, 'settings')
    ok, what = Setup.save(Setup.changes(form{ directory = '/read-only/Readeck' }, SIGNED_IN, 1000))
    eq(ok, false)
    eq(what, 'folder')
    eq(files['settings/readeck.lua'], nil, 'nothing saved')
end)

test('articles get a folder of their own', function()
    folders = { ['/books'] = { 'a novel.epub' }, ['/empty'] = {}, ['/articles'] = { 'One [rd-id_abc].epub' },
        ['/x/Readeck'] = { 'notes.txt' }, ['/'] = { 'books' } }
    eq(Setup.folderFor('/books'), '/books/Readeck')
    eq(Setup.folderFor('/books/'), '/books/Readeck')
    eq(Setup.folderFor('/empty'), '/empty')
    eq(Setup.folderFor('/articles'), '/articles')
    eq(Setup.folderFor('/x/Readeck'), '/x/Readeck')
    eq(Setup.folderFor('/'), '/Readeck')
end)

print(count .. ' tests passed')
