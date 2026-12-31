# Storyteller plugin for KOReader

> [!NOTE]
>
> This is my fork of [xrishox's plugin](https://github.com/xrishox/Storyteller-Koreader-Plugin). It is not affiliated with that plugin or with the Storyteller project, so do not report its problems there.

With this plugin, you read the books on your [Storyteller](https://gitlab.com/storyteller-platform/storyteller) server in [KOReader](https://github.com/koreader/koreader), and your place stays the same on all your devices. It shows your library by reading status, date, collection, or series, and downloads books as standard EPUBs or read-alouds. It syncs your reading position while you read.

[ereader-setup](https://github.com/andre5542/ereader-setup) shows how the plugin fits with the server, the phone app, and other devices.

<img src="docs/images/library.png" height="400" alt="Library: nine covers with the progress of each book" /> <img src="docs/images/readeck-set-up.png" height="400" alt="Set up Readeck: the address, the articles folder, and the ways to sign in" />

_`Library` and `Set up Readeck`, in KOReader on a computer with test books._

## What is different

- It syncs highlights, notes, and bookmarks, and sends your reading time. For these, you need [my fork of the server](https://github.com/andre5542/storyteller).
- `Library` shows the books on the device, and it works offline.
- It can install the [Readeck plugin](#readeck-plugin), for articles that you saved on the web.
- `Test connection` says which step failed and what to try.
- It can [update itself](#updates).

[Changes in detail](docs/fork-changes.md) lists everything.

## Install

1. Download `storyteller.koplugin-<version>.zip` from the [latest release](https://github.com/andre5542/storyteller-koreader-plugin/releases/latest). Unzip it in KOReader's `plugins` folder, so that you have `plugins/storyteller.koplugin`.
2. Restart KOReader and open `Tools > Storyteller`.
3. In `Set server URL`, enter the address of your server. Use its final address, because the plugin does not follow redirects that need your sign-in.
4. Choose `Link device`. Open the address that it shows, sign in to Storyteller, and enter the code.
5. Choose `Browse books` and download a book.

If something does not work, choose `Test connection`. It tests the Wi-Fi, the address, the server, `storyteller.local`, and the link, then says which step failed and what to try. It saves the result in `storyteller-selftest.txt` in KOReader's folder.

If you change the server address, link the device again.

## Reading position

The plugin sends your place while you read. If you were offline, it sends the place when the Wi-Fi is back. If another device saved a newer place, it asks which one to keep. If you chose the wrong one, use `Undo sync choice`.

Storyteller and KOReader describe a place differently, so the plugin translates between them. Most books open at the exact place. In some unusual EPUBs, the place can be slightly off.

You can also use `Push reading position` and `Fetch reading position`, or put them on a gesture.

## Highlights, notes, and bookmarks

The plugin syncs them when you open or close a book, a few seconds after a change, and when the device wakes. To get the highlights from your other devices for all your books, without opening them, choose `Sync highlights for all books`.

- If you delete a highlight on one device, it goes away everywhere. If you remove a book from the device, nothing else is deleted.
- If you change the same highlight on two devices, the newer change wins.
- If the text of a highlight is not in your copy of the book, the plugin skips it.
- KOReader does not have every color and style, so it shows its default instead.

To sync only when you ask, turn off `Sync highlights and bookmarks automatically`.

## Reading time

The plugin measures how long you read each Storyteller book, and the server adds it to its Stats page. It counts at most two minutes for each page, so a book that you leave open does not add hours. It ignores sessions shorter than 30 seconds. Sessions wait on the device until the server has them.

To stop this, turn off `Send reading time to Storyteller`.

## Library

`Library` shows the books in your home folder and in the Storyteller download folder, as covers or as a list. You do not need an account or a connection.

- You can sort by title, author, series, genre, date added, or last read, and filter by reading status. To search, hold the menu button at the top left.
- Tap a book to open it. Hold it to change its status, see its details, or see the rest of its series.
- If the device is linked, you can also show the Storyteller books that are not on it yet. Tap one to download it.

The covers come from KOReader's `Cover browser` plugin, which is on by default. In [xrishox's version of Simple UI](https://github.com/xrishox/simpleui.koplugin), add a quick action with `Library (books on this device)` to open the library.

## Readeck plugin

`Install the Readeck plugin` downloads [my fork of the Readeck plugin](https://github.com/andre5542/readeck-koplugin), which has its own menu. Later, the same entry updates it and keeps its settings and articles. If a download fails, nothing changes.

`Set up Readeck` then does the setup on one screen. It starts with the address of your Storyteller server on Readeck's port, 8000. Tap a line to change it.

- `Sign in` asks for your Readeck password. The plugin sends it only to that address and does not save it.
- `Use a code` shows a code that you approve on your phone. If your account has two-step sign-in, you must use this one.

Nothing is saved until you sign in or choose `Save without signing in`. If Readeck is already set up, this only changes the address and the sign-in.

If you set up Readeck in its own menu instead, first turn off `Readeck > Settings > Article actions > Process completion actions when syncing`. If you leave it on, the plugin removes the articles that you finish from the device. The [setup guide](https://github.com/andre5542/ereader-setup/blob/main/docs/readeck.md#4-kindle) has the other steps.

## Updates

In `Plugin updates`, choose `Check for updates now`, or turn on `Check once a day on Wi-Fi`. The plugin keeps the old version as `plugins/storyteller.koplugin.bak`. To go back to it, delete `plugins/storyteller.koplugin` and rename the old folder.

## Security

The plugin only syncs books that it downloaded. It does not send the paths of your files. Its logs stay on the device, without sensitive information.

KOReader accepts any certificate from an `https://` server. The connection is encrypted, but the plugin cannot prove which server answers. Read the [audit](docs/compatibility-audit-2026-10-02.md) before you use it on a network that you do not trust.

## For developers

Each merge to `main` that changes the code or this README runs the tests and publishes a release. The version comes from `_meta.lua`, and after that each merge adds one to the last number. For a larger step, change `_meta.lua`. `Update.REPO` in `st_update.lua` and `Readeck.REPO` in `st_readeck.lua` say where the updates come from.

See also [how to run the tests](tests/README.md) and the [notes on earlier releases](docs/release-notes.md).

---

_The rest of this page is upstream xrishox's README, for version 1.1.2, without this fork's changes._

# Storyteller Koreader Plugin

Storyteller Koreader Plugin lets you use your [Storyteller](https://gitlab.com/storyteller-platform/storyteller) library from inside [KOReader](https://github.com/koreader/koreader).

Use it to browse your Storyteller books on your ereader, download them into KOReader, and keep your place in sync with your Storyteller server.

For a better user experience, I recommend [my Simple UI fork](https://github.com/xrishox/simpleui.koplugin). It has native Storyteller integration, but it is not required.

## What It Does

- Browse your Storyteller library directly from KOReader.
- View your books by currently reading, recently added, collections, series, or full library.
- Download standard EPUB books.
- Download Storyteller read-aloud EPUBs when they are available.
- Choose standard EPUB or read-aloud as your preferred download type.
- Send your KOReader reading position to Storyteller.
- Pull your Storyteller reading position into KOReader.
- Automatically sync your place while you read.
- Add KOReader gestures or shortcuts for manual push and pull.
- Use the Simple UI Storyteller page with the same Storyteller account and downloads.

## Privacy And Safety

- The plugin only syncs books downloaded through this plugin.
- It checks that a local book still matches the Storyteller book before syncing.
- It does not send your local file paths or KOReader's private position data to Storyteller.
- Logs stay on your device and redact sensitive information.

## Setup

1. Install the plugin folder as `storyteller.koplugin` in KOReader's plugins folder.
2. Open KOReader.
3. Go to `Tools` -> `Storyteller`.
4. Set your Storyteller server URL.
5. Link your device.
6. Browse your library and download a book.

## Notes

Storyteller and KOReader describe reading position differently. This plugin translates between them. For normal EPUB books it uses the book chapter and reading progress. For read-aloud books it can also use Storyteller's text/audio alignment data when it is available.

Most books should restore to the expected place. Some unusual EPUB files may restore slightly less precisely because the two apps do not use the exact same position system.

## Compatibility

Version `1.1.2` was validated against Storyteller `web-v3.0.0-beta.46`, KOReader KindleHF `v2026.07.2`, and the SimpleUI fork `v2.7.1-storyteller.3`. Storyteller v3 beta still uses the `/api/v2` endpoints used by this plugin.

Version `1.1.2` fixes false “older Storyteller file version” warnings after server library scans. When the same asset's timestamp changes, the plugin requests one byte of the server file to check its full-file SHA-256 header and size. Identical files keep their reading progress and receive the verified metadata timestamp; changed files still require a new download. This applies when opening from the library, syncing in the reader, and syncing on close. Failed verification remains retryable and does not certify a file as current.

This update fixes nullable API responses in SimpleUI, server/account changes, progress conflicts, offline retries and pending progress, download integrity, and encoded EPUB resource references. See the [full audit and remaining limitations](docs/compatibility-audit-2026-10-02.md) and [regression test instructions](tests/README.md).

Unsent automatic progress is saved when the book closes or KOReader suspends and retried when that book is reopened. A server URL change requires linking again. Use the final server URL: authenticated redirects are deliberately rejected.

**Transport limitation:** the installed KOReader HTTPS client disables certificate verification by default. HTTPS encryption alone does not authenticate the server in this plugin. See the audit before treating the connection as secure on an untrusted network.

### Reliability update in 1.1.0-alpha

- Network requests run in background subprocesses for linking, browsing, downloads, and syncing. Downloads have a Cancel button and allow up to 30 minutes while retaining the connection timeout. SimpleUI can use the new optional async entry point with the adapter below; the existing API methods remain compatible.
- Settings and sidecar writes check write, flush, fsync, close and rename results. Failed sidecar updates remain retryable in memory while KOReader is running, and storage errors are reported.
- Book replacements stage their new metadata before committing the EPUB. Interrupted metadata commits recover on the next open or browse. No old-book backup is created.
- Requests for a closed document or changed account cannot apply stale results. Acknowledging an earlier upload preserves page turns recorded during that request.

The intentional backward-progress protection and 15-second suppression after applying a server position are unchanged. No KOReader core files or HTTP/TLS verification policy were changed. A storage failure can still prevent persistence across a crash or power loss; keep KOReader open until the storage problem is resolved.

### SimpleUI background loading

Install [SimpleUI `v2.7.1-storyteller.3`](https://github.com/xrishox/simpleui.koplugin/releases/tag/v2.7.1-storyteller.3) alongside this release. It includes background library loading, cancellation, and the exit fix; no manual patch is needed. The background-loading integration in `v2.7.1-storyteller.2` remains compatible.

For users staying on the previous SimpleUI release:

The released SimpleUI fork `v2.7.1-storyteller.1` remains compatible with this companion. Its library screen requires a small adapter to load in the background and cancel a request when closed. The companion ZIP does not replace SimpleUI files automatically.

The [adapter patch](docs/simpleui-background-loading.patch) is included for that exact SimpleUI version. Apply it from a checkout of `xrishox/simpleui.koplugin`:

```sh
git apply --check /path/to/Storyteller-Koreader-Plugin/docs/simpleui-background-loading.patch
git apply /path/to/Storyteller-Koreader-Plugin/docs/simpleui-background-loading.patch
```

With KOReader closed, copy the resulting `screens/sui_storyteller.lua` to the same location in the installed `simpleui.koplugin` folder. If the patch is already applied, no further change is needed. The adapter also works with older companion versions.
