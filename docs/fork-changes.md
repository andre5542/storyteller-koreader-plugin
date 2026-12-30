# What this fork adds to the Storyteller plugin

This fork is [xrishox's Storyteller KOReader plugin](https://github.com/xrishox/Storyteller-Koreader-Plugin)
(upstream's newest release is 1.1.2) with the additions below. The
[README](../README.md) has the set-up steps and the details of each feature;
[release notes](release-notes.md) cover upstream's earlier releases.

Each feature says the first release that has it. The fork's first release is
1.2.0 (December 19, 2026); every merge to `main` publishes the next one. Open
pull requests are not in any release.

## Sync

- **Highlights, notes and bookmarks** sync both ways with the other devices
  and the server's Highlights page: on open, after a change, on wake and on
  close, or on demand. Deletions sync too, and the newer change wins. `Sync
  highlights for all books` brings in other devices' highlights without
  opening each book. Needs a server with annotation sync, which the
  [Storyteller fork](https://github.com/andre5542/storyteller) has; with
  upstream Storyteller the plugin sends nothing. (1.2.0)
- **Reading time** is sent to the Storyteller fork's Stats page, counted
  between page turns the way KOReader's own statistics count it, and can be
  turned off. (1.2.0)
- **Positions from newer KOReader builds** are read exactly. KOReader
  nightlies from August 2026 write positions in a form upstream doesn't
  recognise, so its pushes fell back to a whole-book percentage. (1.2.0)
- **Server positions KOReader rejects** land closer: a chapter start, or a
  spot in the blank space between paragraphs, now opens at the right place
  instead of falling through to a rougher method. (1.2.0)
- **A clearer question about two places**: when another device saved a newer
  place, the question names that device (with a server that has v3 progress),
  the chapter and percentage on both sides, and when it was saved ("today at
  09:12"). A book opened on the Kindle for the first time goes straight to the
  other device's place, since there is none on the Kindle to lose.
- **Undo sync choice** in the Storyteller menu goes back when you picked the
  wrong place: to yours after `Use server`, to the other device's after `Keep
  local and sync` or `Do nothing`. The place it goes to is sent like a page
  turn. Choose it again to return. (next release)
- **Browse books says what to do** when it can't show the library: link the
  device again when its link ran out, or check the server and the network.
- **Book checks retry**: a one-off failure while checking that a book matches
  the server is tried again, and the file check waits up to 60 seconds for big
  read-aloud books, more so through a relay or a hotspot. (1.2.1)
- **Places read offline** are sent once Wi-Fi is back, with the book still
  closed. Upstream sends them only when that book is opened again. If another
  device moved meanwhile, the book asks when it is opened. (next release)

## Library

- **Library of the books on the device**, like CrossPoint and CrossInk's
  Library screen: a grid of covers or a list, sorts (date added, title,
  author, recently read, series, genre), search, status filters, and
  Storyteller's series, tags and collections for books that came from it.
  It works offline and needs no account. (1.3.0)
- **Browse books stays open.** Choosing a row (a list, a series, a collection,
  `Back`) closed the whole window instead of opening that list. It now stays
  until you close it or a book opens. (1.3.2)

## Updates

- **Plugin updates** in the Storyteller menu: check now, or once a day on
  Wi-Fi. The plugin downloads the fork's newest release, keeps the old copy
  as `storyteller.koplugin.bak` and offers to restart KOReader. (1.2.0)
- **Install the Readeck plugin** from the Storyteller menu, without a
  computer, and update it there later. It downloads
  [the Readeck fork](https://github.com/andre5542/readeck-koplugin), checks it,
  keeps an older copy as `readeck.koplugin.bak` and offers to restart KOReader.
  Readeck's settings, sign-in and articles stay. (next release)
- **Set up Readeck** from the Storyteller menu: it takes the address from
  Storyteller's, shows every setting before it saves, and signs in with a
  password (not saved) or a code. (next release)
- Releases publish themselves on every merge to `main`, after the tests pass.

## Screenshots

None yet. The library view and the sync menus still need pictures taken in
KOReader's emulator with test data.
