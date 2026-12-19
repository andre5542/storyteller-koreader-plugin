# Storyteller Koreader Plugin

> **This is a personal fork of [xrishox/Storyteller-Koreader-Plugin](https://github.com/xrishox/Storyteller-Koreader-Plugin)**, not affiliated with the Storyteller project. It adds support for positions written by newer KOReader builds, better placement of server positions KOReader rejects, and [updates from this fork's releases](#updates-from-github-releases). Below the line is the original README, with install and update notes kept current.
>
> ---

Storyteller Koreader Plugin lets you use your [Storyteller](https://gitlab.com/storyteller-platform/storyteller) library from inside [KOReader](https://github.com/koreader/koreader).

Use it to browse your Storyteller books on your ereader, download them into KOReader, and keep your place in sync with your Storyteller server.

For a better user experience, the original author recommends [their Simple UI fork](https://github.com/xrishox/simpleui.koplugin). It has native Storyteller integration, but it is not required.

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
- Sync highlights, notes and bookmarks between devices, when your Storyteller server supports it (see below).
- Send reading time to Storyteller's reading and listening stats, when your server supports it (see below).
- Use the Simple UI Storyteller page with the same Storyteller account and downloads.

## Privacy And Safety

- The plugin only syncs books downloaded through this plugin.
- It checks that a local book still matches the Storyteller book before syncing.
- It does not send your local file paths or KOReader's private position data to Storyteller.
- Logs stay on your device and redact sensitive information.

## Setup

1. Download `storyteller.koplugin-<version>.zip` from this fork's [Releases](https://github.com/andre5542/storyteller-koreader-plugin/releases) and unzip it into KOReader's `plugins` folder, so you get `plugins/storyteller.koplugin`.
2. Open KOReader.
3. Go to `Tools` -> `Storyteller`.
4. Set your Storyteller server URL.
5. Choose `Link device`, then open the address it shows and enter the code while signed in to Storyteller.
6. Browse your library and download a book.

## Notes

Storyteller and KOReader describe reading position differently. This plugin translates between them. For normal EPUB books it uses the book chapter and reading progress. For read-aloud books it can also use Storyteller's text/audio alignment data when it is available.

Most books should restore to the expected place. Some unusual EPUB files may restore slightly less precisely because the two apps do not use the exact same position system.

## Highlights, notes and bookmarks

On a Storyteller server that offers annotation sync, the plugin keeps your highlights, notes and bookmarks in step with your other devices and the server's Highlights page. It syncs a few seconds after you open a book, about ten seconds after you add, change or delete a highlight or bookmark, when the device wakes or reconnects, and once more when you close the book. `Tools` -> `Storyteller` -> `Sync highlights and bookmarks now` syncs straight away, and a gesture can do the same. Turn `Sync highlights and bookmarks automatically` off to sync only when you ask.

`Tools` -> `Storyteller` -> `Sync highlights for all books` brings highlights, notes and bookmarks from your other devices into every book you downloaded through the plugin, without opening them. It skips the book that's open (that one syncs as usual), and books whose highlights are still in KOReader's older format, which sync the first time you open them. Highlights you made on this device are sent when you next open their book, and a highlight the server couldn't place in your copy arrives then too.

- Only books downloaded through this plugin take part, and only EPUBs.
- Highlights you already have are sent the first time a book syncs.
- Deleting a highlight on any device deletes it everywhere. Removing a book from the device deletes nothing.
- When the same highlight is changed on two devices, the newer change wins.
- Highlights from another copy of the book (for example the read-aloud copy) land where the server found the same text. A highlight whose text isn't in this copy is skipped and counted in the manual sync message.
- Colours and highlight styles KOReader doesn't have fall back to its defaults.
- On a server without annotation sync (upstream Storyteller), the plugin asks once whether it is supported and sends nothing else.

The plugin keeps its sync records in the book's own KOReader settings, next to the highlights, so both are always kept or removed together.

## Reading time

On a Storyteller server that shows reading and listening stats, the plugin measures how long you read books downloaded from Storyteller and sends it, so the server's Stats page adds your Kindle reading to your listening in the app.

- Time is counted between page turns, at most two minutes per page, the way KOReader's own statistics count it. A book left open doesn't add hours.
- A pause of more than ten minutes ends a reading session, and the next page turn starts a new one. Sessions shorter than 30 seconds are left out.
- Sessions wait on the device until the server has them, and go out when you close the book, open one, or reconnect. Sending one twice never counts it twice.
- `Tools` -> `Storyteller` -> `Send reading time to Storyteller` turns it off. Books from elsewhere are never measured.

## Compatibility

Version `1.1.2` (this fork's code says `1.1.2-xpointer-fix`; a release build takes the tag's version) was validated against Storyteller `web-v3.0.0-beta.46`, KOReader KindleHF `v2026.07.2`, and the SimpleUI fork `v2.7.1-storyteller.3`. Storyteller v3 beta still uses the `/api/v2` endpoints used by this plugin.

Unsent automatic progress is saved when the book closes or KOReader suspends and retried when that book is reopened. A server URL change requires linking again. Use the final server URL: authenticated redirects are deliberately rejected.

**Transport limitation:** the installed KOReader HTTPS client disables certificate verification by default. HTTPS encryption alone does not authenticate the server in this plugin. See the [audit](docs/compatibility-audit-2026-10-02.md) before treating the connection as secure on an untrusted network.

Notes on earlier releases (1.1.2, 1.1.0-alpha) and SimpleUI background loading are in [docs/release-notes.md](docs/release-notes.md).

## Updates from GitHub releases

The Storyteller menu has **Plugin updates**: *Check for updates now* and *Check once a day on Wi-Fi*. The plugin asks GitHub for the latest release of the repository set in `st_update.lua` (`Update.REPO`, as `owner/name`), downloads the release's `storyteller.koplugin-*.zip`, keeps the old copy as `plugins/storyteller.koplugin.bak`, swaps the new copy in and offers to restart KOReader. The repository must be public.

To publish a release, push a tag such as `v1.2.0`, or publish a release with a new tag like that from the Releases page. The workflow in `.github/workflows/release.yml` builds the zip, writes the tag's version into `_meta.lua`, and attaches the zip to the release. GitHub Actions must be enabled on the repository (forks start with them off). If a tag was made while they were off, run the Release workflow by hand from the Actions tab with that tag name.

To roll back by hand: delete `plugins/storyteller.koplugin` and rename `storyteller.koplugin.bak` back to `storyteller.koplugin`.
