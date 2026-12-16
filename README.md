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

## Compatibility

Version `1.1.2` (this fork's code says `1.1.2-xpointer-fix`; a release build takes the tag's version) was validated against Storyteller `web-v3.0.0-beta.46`, KOReader KindleHF `v2026.07.2`, and the SimpleUI fork `v2.7.1-storyteller.3`. Storyteller v3 beta still uses the `/api/v2` endpoints used by this plugin.

Unsent automatic progress is saved when the book closes or KOReader suspends and retried when that book is reopened. A server URL change requires linking again. Use the final server URL: authenticated redirects are deliberately rejected.

**Transport limitation:** the installed KOReader HTTPS client disables certificate verification by default. HTTPS encryption alone does not authenticate the server in this plugin. See the [audit](docs/compatibility-audit-2026-10-02.md) before treating the connection as secure on an untrusted network.

Notes on earlier releases (1.1.2, 1.1.0-alpha) and SimpleUI background loading are in [docs/release-notes.md](docs/release-notes.md).

## Updates from GitHub releases

The Storyteller menu has **Plugin updates**: *Check for updates now* and *Check once a day on Wi-Fi*. The plugin asks GitHub for the latest release of the repository set in `st_update.lua` (`Update.REPO`, as `owner/name`), downloads the release's `storyteller.koplugin-*.zip`, keeps the old copy as `plugins/storyteller.koplugin.bak`, swaps the new copy in and offers to restart KOReader. The repository must be public.

To publish a release, push a tag such as `v1.2.0`, or publish a release with a new tag like that from the Releases page. The workflow in `.github/workflows/release.yml` builds the zip, writes the tag's version into `_meta.lua`, and attaches the zip to the release. GitHub Actions must be enabled on the repository (forks start with them off). If a tag was made while they were off, run the Release workflow by hand from the Actions tab with that tag name.

To roll back by hand: delete `plugins/storyteller.koplugin` and rename `storyteller.koplugin.bak` back to `storyteller.koplugin`.
