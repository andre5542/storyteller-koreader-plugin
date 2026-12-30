# Storyteller Koreader Plugin

> **This is a personal fork of [xrishox/Storyteller-Koreader-Plugin](https://github.com/xrishox/Storyteller-Koreader-Plugin)**, not affiliated with the Storyteller project. It adds support for positions written by newer KOReader builds, better placement of server positions KOReader rejects, and [updates from this fork's releases](#updates-from-github-releases). Below the line is the original README, with install and update notes kept current.
>
> ---

Storyteller Koreader Plugin lets you use your [Storyteller](https://gitlab.com/storyteller-platform/storyteller) library from inside [KOReader](https://github.com/koreader/koreader).

Use it to browse your Storyteller books on your ereader, download them into KOReader, and keep your place in sync with your Storyteller server.

For a better user experience, the original author recommends [their Simple UI fork](https://github.com/xrishox/simpleui.koplugin). It has native Storyteller integration, but it is not required.

## What It Does

- Browse your Storyteller library directly from KOReader.
- See the books on your device as a grid of covers or a list, like CrossPoint's Library, offline (see below).
- View your books by currently reading, recently added, collections, series, or full library.
- Download standard EPUB books.
- Download Storyteller read-aloud EPUBs when they are available.
- Choose standard EPUB or read-aloud as your preferred download type.
- Send your KOReader reading position to Storyteller.
- Pull your Storyteller reading position into KOReader.
- Go back to the other place if you picked the wrong one (`Undo sync choice`).
- Automatically sync your place while you read.
- Add KOReader gestures or shortcuts for manual push and pull.
- Sync highlights, notes and bookmarks between devices, when your Storyteller server supports it (see below).
- Send reading time to Storyteller's reading and listening stats, when your server supports it (see below).
- Install the separate [Readeck plugin](#readeck-plugin), for web articles saved on a Readeck server.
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

## Library

`Tools` -> `Storyteller` -> `Library` shows the books on this device the way CrossPoint and CrossInk's Library screen does. It works offline, and you don't need a Storyteller account for it.

- **Grid or list:** a 3 by 3 grid of covers (4 by 2 in landscape), or a list with a small cover, the author and series, and headings for each month, letter, author, series or genre.
- **Sorts:** date added (when the file arrived on the device), title, author by last name, author by first name, recently read, series and genre, each either way. Recently read lists only books opened somewhere. Series and author sorts keep a series in order.
- **On each book:** KOReader's progress, or `Read` with a corner mark. The list also shows read-aloud copies and books that came from Storyteller.
- **Search and filters:** hold the menu button at the top left to search titles, authors, narrators, series, tags and file names. The menu also filters by status (to read, reading, read) and can hide books you've read.
- **Tap a book** to open it. **Hold a book** to mark it reading, on hold or finished, see KOReader's book information, show the rest of its series, or switch between a Storyteller book's read-aloud and ebook copies.

Books are found in the home folder and the Storyteller download folder, and their covers and details come from KOReader's own cover cache (the `Cover browser` plugin, on by default), which reads new books in the background the first time.

Books downloaded from Storyteller also get Storyteller's names, series, tags and collections, from a copy of the server's list kept on the device and updated whenever Wi-Fi is already on. With a linked account the menu can also show only Storyteller books, only read-aloud copies, one Storyteller collection, or add the Storyteller books that are not on the device; tapping one of those downloads it and opens it.

To open the library from Simple UI, add a quick action with the system action `Library (books on this device)`, or put the same action on a gesture. Simple UI's own Storyteller button still opens Simple UI's Storyteller page.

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

## Connection test

**Storyteller > Test connection** checks the same steps as CrossInk's self-test on the X3 and says which one fails and what to try:

1. **Wi-Fi:** on and connected. When it is off, the result screen has a button that turns it on and runs the test again.
2. **Server address:** set in the plugin.
3. **Storyteller server:** the configured address answers within 6 seconds. Any answer counts, as on the X3; a server error (5xx) is a warning. A failure says whether the name was not found, the connection was refused or nothing answered.
4. **storyteller.local (port 8001):** the fixed local address the X3 also checks. While the configured address works, a failure here is only a warning.
5. **Device link:** the server accepts this device's link (`/api/v2/user`), or says to link again.

The test runs in the background and also saves its result, without the token, to `storyteller-selftest.txt` in KOReader's folder. It can be put on a gesture as *Test Storyteller connection*.

## Readeck plugin

**Storyteller > Install the Readeck plugin** downloads [this fork's Readeck plugin](https://github.com/andre5542/readeck-koplugin) from GitHub, puts it next to this one and offers to set it up. After a restart, Readeck has its own menu, next to Storyteller's. It is a separate plugin with its own server and sign-in.

- Once it is installed, the entry reads **Readeck plugin updates**. Choose it to look for a newer copy. Nothing checks by itself.
- An update, or replacing a copy you put there by hand, leaves Readeck's settings, sign-in and articles alone. The old copy is kept as `plugins/readeck.koplugin.bak`.
- The download is unpacked and checked before anything is replaced. If it fails, is cut off or is damaged, nothing changes.

**Storyteller > Set up Readeck** fills in that plugin's settings and signs it in. One screen shows every value, and a tap changes it:

| Line | Starts as |
| --- | --- |
| Address | Storyteller's machine, on Readeck's port 8000. The screen says whether a Readeck answers there |
| Articles folder | `Readeck` in the home folder |
| Finished articles | Stay on this device. In Readeck's own menu, a sync removes them by default |
| Reading progress | Synced with Readeck |

- **Sign in** asks for your Readeck username and password. The username starts as Storyteller's. The password goes only to that address and is not saved: the plugin uses it to approve its own sign-in code and keeps the token it gets.
- **Use a code** needs no password here: approve the code on your phone or computer. Two-step sign-in in Readeck always uses the code.
- **Nothing is saved** until you sign in or choose **Save without signing in**.
- **If Readeck is already set up**, it asks first, and changes only the address and the sign-in.
- If you set Readeck up in its own menu instead, first turn off `Readeck > Settings > Article actions > Process completion actions when syncing`, or articles you finish are removed from the device.

Readeck's plugin has no releases, so the entry installs the newest commit on its `main` branch that changed the plugin. The repository is set in `st_readeck.lua` (`Readeck.REPO`).

## Compatibility

Version `1.1.2` was validated against Storyteller `web-v3.0.0-beta.46`, KOReader KindleHF `v2026.07.2`, and the SimpleUI fork `v2.7.1-storyteller.3`. Storyteller v3 beta still uses the `/api/v2` endpoints used by this plugin.

Unsent automatic progress is saved when the book closes or KOReader suspends and retried when that book is reopened. A server URL change requires linking again. Use the final server URL: authenticated redirects are deliberately rejected.

**Transport limitation:** the installed KOReader HTTPS client disables certificate verification by default. HTTPS encryption alone does not authenticate the server in this plugin. See the [audit](docs/compatibility-audit-2026-10-02.md) before treating the connection as secure on an untrusted network.

Notes on earlier releases (1.1.2, 1.1.0-alpha) and SimpleUI background loading are in [docs/release-notes.md](docs/release-notes.md).

## Updates from GitHub releases

The Storyteller menu has **Plugin updates**: *Check for updates now* and *Check once a day on Wi-Fi*. The plugin asks GitHub for the latest release of the repository set in `st_update.lua` (`Update.REPO`, as `owner/name`), downloads the release's `storyteller.koplugin-*.zip`, keeps the old copy as `plugins/storyteller.koplugin.bak`, swaps the new copy in and offers to restart KOReader. The repository must be public.

Releases publish themselves: every merge to `main` that changes the plugin runs `.github/workflows/release.yml`, which runs the tests, builds the zip and publishes the release. The version is the one in `_meta.lua` until it has been released; after that each merge takes the next patch number (1.2.1, 1.2.2, ...). Bump `_meta.lua` for a minor or major version. A tag pushed by hand, or the Release workflow run by hand from the Actions tab, still works. GitHub Actions must be enabled on the repository (forks start with them off).

To roll back by hand: delete `plugins/storyteller.koplugin` and rename `storyteller.koplugin.bak` back to `storyteller.koplugin`.
