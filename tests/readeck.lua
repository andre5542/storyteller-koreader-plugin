-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Installing the Readeck plugin. Plain Lua 5.1 or LuaJIT on Linux or macOS,
-- no KOReader needed:
--   lua tests/readeck.lua
-- GitHub's answers are canned. The zips, folders and swaps are real, made in a
-- temporary folder with the zip and unzip commands (the plugin itself uses
-- unzip on KOReader builds without an archiver).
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
local function sh(command)
    local pipe = io.popen(command .. ' 2>/dev/null')
    local out = pipe:read('*a')
    pipe:close()
    return (out:gsub('%s+$', ''))
end
local function write(path, text)
    sh('mkdir -p "$(dirname \'' .. path .. '\')"')
    local file = assert(io.open(path, 'wb'))
    file:write(text)
    file:close()
end
local function read(path)
    local file = io.open(path, 'rb')
    if not file then return nil end
    local text = file:read('*a')
    file:close()
    return text
end

-- LuaFileSystem, as far as the plugin uses it.
local function mode(path, follow)
    if not follow and sh('test -L "' .. path .. '" && echo y') == 'y' then return 'link' end
    if sh('test -d "' .. path .. '" && echo y') == 'y' then return 'directory' end
    if sh('test -e "' .. path .. '" && echo y') == 'y' then return 'file' end
end
package.loaded['libs/libkoreader-lfs'] = {
    attributes = function(path) return mode(path, true) end,
    symlinkattributes = function(path) return mode(path, false) end,
    mkdir = function(path) return os.execute('mkdir "' .. path .. '" 2>/dev/null') end,
    rmdir = function(path) return os.execute('rmdir "' .. path .. '" 2>/dev/null') end,
    dir = function(path) return sh('ls -a "' .. path .. '"'):gmatch('[^\n]+') end,
}

local answers, requests = {}, {}
local function request(args)
    table.insert(requests, args.url)
    local answer = answers[args.url]
    if not answer then return nil, 'host not found' end
    if answer.code == 200 then args.sink(answer.body) end
    return 1, answer.code, answer.headers or {}
end
package.loaded['socket.http'] = { request = request }
package.loaded['ssl.https'] = { request = request }
package.loaded['ltn12'] = { sink = { table = function(t)
    return function(chunk) if chunk then table.insert(t, chunk) end return 1 end
end } }
package.loaded['socketutil'] = { set_timeout = function() end, reset_timeout = function() end }
local decoded = {}
package.loaded['rapidjson'] = { decode = function(text) return decoded[text] or error('not JSON') end }

local ROOT = sh('pwd')
local TMP = sh('mktemp -d')
local PLUGINS = TMP .. '/plugins'
sh('mkdir -p "' .. PLUGINS .. '" && cp -r "' .. ROOT .. '" "' .. PLUGINS .. '/storyteller.koplugin"')
package.path = PLUGINS .. '/storyteller.koplugin/?.lua;' .. package.path
local Update = require('st_update')
local Readeck = require('st_readeck')

local config = { get = function(_, _, default) return default end }
local OLD, NEW = ('a1'):rep(20), ('b2'):rep(20)
local API = 'https://api.github.com/repos/andre5542/readeck-koplugin'
local LIST = API .. '/commits?sha=main&path=readeck.koplugin&per_page=1'
local ZIP = TMP .. '/readeck-install.zip'
local INSTALLED = PLUGINS .. '/readeck.koplugin'

-- What GitHub packs: the whole repository in one folder, and the commit as
-- the zip's comment, which is the end of the file.
local function repositoryZip(commit, files)
    local top = TMP .. '/pack/andre5542-readeck-koplugin-' .. commit:sub(1, 7)
    sh('rm -rf "' .. TMP .. '/pack"')
    write(top .. '/README.md', 'not needed on the device')
    write(top .. '/e2e/readeck.koplugin.lua', 'not Lua either (')
    for name, text in pairs(files) do write(top .. '/' .. name, text) end
    sh('cd "' .. TMP .. '/pack" && zip -qr ../repo.zip . && cd .. && rm -rf pack')
    local zip = read(TMP .. '/repo.zip')
    os.remove(TMP .. '/repo.zip')
    return zip:sub(1, -3) .. string.char(#commit, 0) .. commit
end
local function pluginFiles(version)
    return {
        ['readeck.koplugin/main.lua'] = 'return { version = "' .. version .. '" }',
        ['readeck.koplugin/_meta.lua'] = 'return { version = require("readeck.version") }',
        ['readeck.koplugin/readeck/version.lua'] = '-- The version.\nreturn "' .. version .. '"',
        ['readeck.koplugin/readeck/sync/articles.lua'] = 'return {}',
    }
end
local function publish(commit, zip)
    answers, requests = {}, {}
    decoded.list = { { sha = commit, commit = { committer = { date = '2026-12-23T16:49:39Z' } } } }
    answers[LIST] = { code = 200, body = 'list' }
    local packed = 'https://codeload.github.com/' .. commit
    answers[API .. '/zipball/' .. commit] = { code = 302, headers = { location = packed } }
    answers[packed] = { code = 200, body = zip }
end
local function install()
    local latest = Readeck:fetchLatest(config)
    if not latest.ok then return latest end
    local result = Readeck:prepare(latest, ZIP)
    if not result.ok then Readeck:cleanUp(ZIP); return result end
    local ok, err = Readeck:finish(result.fresh)
    return { ok = ok, detail = err }
end
local function reset()
    sh('rm -rf "' .. INSTALLED .. '" "' .. INSTALLED .. '.bak"')
    Readeck.restart_needed = false
end
-- Nothing may stay behind in the plugins folder or next to it.
local function noLeftovers()
    eq(sh('ls -A "' .. PLUGINS .. '" | grep -v koplugin'), '', 'leftovers in plugins')
    eq(read(ZIP), nil, 'the zip')
end

test('a first install puts only the plugin folder in place', function()
    reset()
    eq(Readeck:installed(), nil)
    eq(Readeck:menuText(), 'Install the Readeck plugin')
    publish(NEW, repositoryZip(NEW, pluginFiles('0.1.1')))
    local result = install()
    assert(result.ok, tostring(result.kind) .. ' ' .. tostring(result.detail))
    eq(sh('cd "' .. INSTALLED .. '" && find . -type f | sort | tr "\n" " "'),
        './.installed-commit ./_meta.lua ./main.lua ./readeck/sync/articles.lua ./readeck/version.lua')
    eq(Readeck:installed().version, '0.1.1')
    eq(Readeck:installed().commit, NEW)
    eq(mode(INSTALLED .. '.bak'), nil, 'no backup of nothing')
    noLeftovers()
end)

test('the menu asks for the restart until KOReader has restarted', function()
    eq(Readeck:menuText(), 'Readeck plugin (restart KOReader to use it)')
    Readeck.restart_needed = false
    eq(Readeck:menuText(), 'Readeck plugin updates (version 0.1.1)')
end)

test('the question says what will happen', function()
    local latest = { commit = NEW, date = '2026-12-23' }
    local text, action = Readeck.question(nil, latest)
    has(text, 'Install the Readeck plugin?')
    has(text, '2026-12-23')
    eq(action, 'Install')
    eq(Readeck.question({ version = '0.1.1', commit = NEW }, latest), nil)
    text, action = Readeck.question({ version = '0.1.1', commit = OLD }, latest)
    has(text, 'A newer Readeck plugin is available')
    has(text, 'settings, sign-in and articles stay')
    eq(action, 'Update')
    text, action = Readeck.question({ version = '0.1.1' }, latest)
    has(text, 'copied by hand')
    has(text, 'settings, sign-in and articles stay')
    eq(action, 'Replace')
    has(Readeck.doneText(false), 'Storyteller > Set up Readeck')
    has(Readeck.doneText(false), 'a sync removes the articles you finished')
    assert(not Readeck.doneText(true):find('Set up', 1, true), 'an update repeats the first-time advice')
end)

test('an update replaces the copy, keeps the old one and leaves the settings', function()
    reset()
    write(TMP .. '/settings/readeck.lua', 'return { ["readeck"] = { ["access_token"] = "made-up" } }')
    write(INSTALLED .. '/main.lua', 'old')
    write(INSTALLED .. '/gone_in_the_new_one.lua', 'old')
    eq(Readeck:installed().commit, nil, 'a copy put there by hand')
    publish(NEW, repositoryZip(NEW, pluginFiles('0.1.2')))
    assert(install().ok)
    eq(Readeck:installed().version, '0.1.2')
    eq(mode(INSTALLED .. '/gone_in_the_new_one.lua'), nil)
    eq(read(INSTALLED .. '.bak/main.lua'), 'old')
    has(read(TMP .. '/settings/readeck.lua'), 'made-up')
    noLeftovers()
end)

-- Every failure below must leave the installed copy as it was.
local function failsAndKeeps(kind, zip)
    reset()
    write(INSTALLED .. '/main.lua', 'mine')
    if zip then publish(NEW, zip) end
    local result = install()
    eq(result.ok, false)
    eq(result.kind, kind)
    eq(read(INSTALLED .. '/main.lua'), 'mine')
    eq(mode(INSTALLED .. '.bak'), nil)
    eq(Readeck.restart_needed, false)
    has(Readeck.errorText(result), 'Nothing was changed.')
    noLeftovers()
    return result
end

test('a download that is cut off changes nothing', function()
    local zip = repositoryZip(NEW, pluginFiles('0.1.2'))
    failsAndKeeps('incomplete', zip:sub(1, math.floor(#zip / 2)))
    failsAndKeeps('incomplete', zip:sub(1, -2))
end)

test('a zip of another commit changes nothing', function()
    failsAndKeeps('incomplete', repositoryZip(OLD, pluginFiles('0.1.2')))
end)

test('a zip damaged in the middle changes nothing', function()
    local files = pluginFiles('0.1.2')
    local zip = repositoryZip(NEW, files)
    -- small files are stored as they are, so this damages one file's text
    local at = zip:find('return {}', 1, true)
    assert(at, 'the file is stored in the zip')
    failsAndKeeps('damaged', zip:sub(1, at - 1) .. 'rEturn {}' .. zip:sub(at + 9))
end)

test('an answer that is not a zip changes nothing', function()
    failsAndKeeps('not_a_zip', '<html>Sign in to this network</html>')
end)

test('a zip without the plugin, or with broken Lua, changes nothing', function()
    failsAndKeeps('damaged', repositoryZip(NEW, { ['other/main.lua'] = 'return {}' }))
    local files = pluginFiles('0.1.2')
    files['readeck.koplugin/readeck/sync/articles.lua'] = 'return {'
    has(failsAndKeeps('damaged', repositoryZip(NEW, files)).detail, 'articles.lua')
end)

test('GitHub out of reach, busy or odd changes nothing', function()
    answers = {}
    failsAndKeeps('network_error')
    has(Readeck.errorText{ kind = 'network_error' }, 'Wi-Fi')
    answers[LIST] = { code = 403 }
    has(Readeck.errorText(failsAndKeeps('http_error')), 'Try again in an hour')
    answers[LIST] = { code = 500 }
    has(Readeck.errorText(failsAndKeeps('http_error')), 'HTTP 500')
    answers[LIST] = { code = 200, body = '<html>' }
    failsAndKeeps('bad_response')
    decoded.empty = {}
    answers[LIST] = { code = 200, body = 'empty' }
    failsAndKeeps('bad_response')
    -- the commit goes into an address, so only a commit is accepted
    decoded.odd = { { sha = '../../../other/repo/zipball/main' } }
    answers[LIST] = { code = 200, body = 'odd' }
    failsAndKeeps('bad_response')
end)

test('a new copy that cannot be moved in puts the old one back', function()
    reset()
    write(INSTALLED .. '/main.lua', 'mine')
    local ok, err = Readeck:finish(TMP .. '/nothing-here')
    eq(ok, false)
    has(err, 'could not move the new copy in')
    eq(read(INSTALLED .. '/main.lua'), 'mine')
    eq(Readeck.restart_needed, false)
end)

test('a linked folder is unlinked, its files stay', function()
    reset()
    write(TMP .. '/checkout/main.lua', 'a developer copy')
    sh('ln -s "' .. TMP .. '/checkout" "' .. INSTALLED .. '"')
    publish(NEW, repositoryZip(NEW, pluginFiles('0.1.2')))
    assert(install().ok)
    publish(NEW, repositoryZip(NEW, pluginFiles('0.1.3')))
    assert(install().ok)
    eq(Readeck:installed().version, '0.1.3')
    eq(read(TMP .. '/checkout/main.lua'), 'a developer copy')
end)

test("the plugin's own update still installs", function()
    local mine = PLUGINS .. '/storyteller.koplugin'
    write(TMP .. '/up/storyteller.koplugin/main.lua', 'return {}')
    write(TMP .. '/up/storyteller.koplugin/_meta.lua', 'return { version = "9.9.9" }')
    sh('cd "' .. TMP .. '/up" && zip -qr ../own.zip .')
    assert(Update:install(TMP .. '/own.zip'))
    eq(Update:currentVersion(), '9.9.9')
    has(read(mine .. '.bak/st_readeck.lua'), 'Installs and updates the Readeck plugin')
    noLeftovers()
end)

sh('rm -rf "' .. TMP .. '"')
print(count .. ' tests passed')
