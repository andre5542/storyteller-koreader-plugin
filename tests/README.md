# Running the compatibility regressions

Run from the plugin repository root with Python 3, LuaJIT, LuaSocket/LuaSec, RapidJSON and LuaFileSystem available. Point at an extracted KOReader v2026.07.2 package and the SimpleUI fork checkout at `v2.7.1-storyteller.3`:

```sh
export KOREADER_ROOT=/path/to/koreader
export SIMPLEUI_ROOT=/path/to/simpleui.koplugin
python3 tests/run.py
```

If Lua modules are installed in a private LuaRocks tree, add its `lib/lua/5.1/?.so` to `LUA_CPATH`. These are test dependencies, not files to copy onto the Kindle. KOReader supplies the runtime dependencies.

The runner starts a loopback-only HTTP fixture on an ephemeral port. It tests real requests, response codes and streamed bytes without a Storyteller account or external service. The Lua suite also uses deterministic failure injection for sink completion, download integrity, nullable responses and sync conflicts. KOReader's actual process, fsync, LuaSettings reader, serializer, socketutil and SHA-256 helpers are loaded from `KOREADER_ROOT`; UI services and document file access are mocked. The suite forks real child processes and runs a simulated UI scheduler to exercise cancellation and stale-result guards. Storage failure injection covers open/write/flush/fsync/close/rename errors and interrupted EPUB/metadata commits. The actual SimpleUI Storyteller screen is loaded from `SIMPLEUI_ROOT`.

This is not a test of a running Storyteller installation or the Kindle display/native reader engine. Fixtures are based on Storyteller `web-v3.0.0-beta.46`; see the [audit](../docs/compatibility-audit-2026-10-02.md) for source references and limits.

Freshness regressions cover metadata-only scans, changed checksums/sizes/asset IDs, readaloud format selection, concurrent pending progress, revision changes during verification, storage failures, and library/reader/close-time entry points. The real HTTP fixture serves the beta.46 one-byte range response with its full-file checksum header; malformed, oversized, incomplete, authentication and timeout responses cannot certify freshness.

## Highlight and bookmark sync

`tests/annotations.lua` covers highlight, note and bookmark sync with fakes for KOReader and the server, so it needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/annotations.lua
```

## Reading position

`tests/sync.lua` covers a place that the server saved but whose reply was lost, with fakes for KOReader, the book's sync record and the server, so it needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/sync.lua
```

## Reading time

`tests/stats.lua` covers reading sessions (time per page, pauses, the outbox and sending) with fakes for KOReader, the config and the server, so it also needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/stats.lua
```

## Book verification

`tests/verify.lua` covers retrying a failed book check, the longer wait for the file hash probe and stopping when the book is closed, with fakes for KOReader and the server. It runs the plugin's coroutine code, so it needs LuaJIT (as KOReader uses):

```sh
luajit tests/verify.lua
```

## Library view

`tests/library.lua` covers the library view's sorting, grouping and filtering, with no KOReader needed:

```sh
lua tests/library.lua
```

To see the view itself, `tests/library_server.py` is a stand-in Storyteller server with made-up books, covers and small EPUBs (it needs Python 3 and Pillow). Run `python3 tests/library_server.py 8765`, then in KOReader's emulator set the server to `http://127.0.0.1:8765`; any linked token works, or put `server_url`, `access_token` and `user_id` straight into `storyteller.lua` in KOReader's data folder.

## Connection test

`tests/selftest.lua` covers the connection test's steps (Wi-Fi, server address, server, storyteller.local, device link), its hints and its report, with fakes for KOReader's network manager, the HTTP client and the API, so it needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/selftest.lua
```

## Readeck plugin installer

`tests/readeck.lua` covers installing, updating and replacing the Readeck plugin, and that a failed, cut-off or damaged download changes nothing. GitHub's answers are canned; the zips and folders are real, in a temporary folder. It needs plain Lua 5.1 or LuaJIT and the `zip` and `unzip` commands:

```sh
lua tests/readeck.lua
```

## Readeck setup

`tests/readeck_setup.lua` covers filling in the Readeck plugin's settings: the address taken from Storyteller's, signing in with a password or a code, what is saved, and that other settings, a refused sign-in or a full disk change nothing. Readeck, KOReader's settings files and folders are small fakes. It needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/readeck_setup.lua
```

## Browse books

`tests/browser.lua` covers which choices in `Browse books` leave its window open, with a fake of KOReader's `Menu` that closes after every choice as the real one does. It needs only plain Lua 5.1 or LuaJIT:

```sh
lua tests/browser.lua
```
