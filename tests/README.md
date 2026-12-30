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

## Tests for this fork's features

These tests use fakes for KOReader and the server, so you do not need a device or KOReader itself. Run them from the root of the repository:

```sh
for test in annotations sync stats verify library selftest readeck readeck_setup browser; do
  luajit "tests/$test.lua" || break
done
```

| Test | What it covers |
|---|---|
| `annotations.lua` | Sync of highlights, notes, and bookmarks |
| `sync.lua` | A place that the server saved but whose answer was lost |
| `stats.lua` | Reading sessions: time on each page, pauses, and the wait until the server has them |
| `verify.lua` | A second try after a failed book test, and the longer wait. It needs LuaJIT. |
| `library.lua` | Sorts, groups, and filters in the library |
| `selftest.lua` | The steps, the advice, and the report of `Test connection` |
| `readeck.lua` | Installation and update of the Readeck plugin, and downloads that fail. It needs `zip` and `unzip`. |
| `readeck_setup.lua` | The address, the sign-in, and the settings of `Set up Readeck` |
| `browser.lua` | Which choices keep `Browse books` open |

All of them except `verify.lua` also run with plain Lua 5.1.

To see the library with test books, run `python3 tests/library_server.py 8765`. It needs Pillow. Then set the server in KOReader's emulator to `http://127.0.0.1:8765`. Any linked token works, or you can write `server_url`, `access_token`, and `user_id` in `storyteller.lua` in KOReader's data folder.
