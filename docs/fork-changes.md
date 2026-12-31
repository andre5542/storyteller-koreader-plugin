# What this fork adds

This page compares the fork with [xrishox's plugin](https://github.com/xrishox/Storyteller-Koreader-Plugin) 1.1.2. The number is the first release that has the feature. The [README](../README.md) explains how to use each one.

## Sync

- Highlights, notes, and bookmarks sync in both directions, for one book or for all of them. This needs the [Storyteller fork](https://github.com/andre5542/storyteller), and upstream Storyteller gets nothing. (1.2.0)
- Reading time goes to the Storyteller fork's Stats page. (1.2.0)
- The plugin reads the positions that KOReader builds write since August 2026. Upstream does not understand them and sends only a percentage of the book. (1.2.0)
- More server positions open at the right place, such as the start of a chapter or the space between two paragraphs. (1.2.0)
- If a test that compares a book with the server fails once, the plugin tries again. It also waits up to 60 seconds for large read-alouds. (1.2.1)
- Places that you read offline go to the server when the Wi-Fi is back. Upstream waits until you open the book again. (1.3.3)
- The question about two places names the other device, and shows the chapter, the percentage, and the time of both. A book that you open for the first time goes to the other device's place without a question. (1.3.4)
- `Undo sync choice` goes to the other place if you chose the wrong one. (1.3.5)
- If the server saved your place but its answer was lost, the plugin does not ask about your own place. (1.3.7)

## Library

- `Library` shows the books on the device, offline, with covers, sorts, search, and filters. (1.3.0)
- `Library` shows the later place if you read on another device, such as the phone. Before, it showed the place where this device stopped. (1.3.11)
- `Browse books` stays open when you choose a list. Upstream closes it. (1.3.2)
- If `Browse books` cannot show the library, it says what to do. (1.3.4)

## Setup and updates

- The plugin updates itself from this fork's releases. (1.2.0)
- `Test connection` finds the step that fails. (1.3.1)
- `Install the Readeck plugin` installs and updates [the Readeck fork](https://github.com/andre5542/readeck-koplugin) without a computer. (1.3.6)
- `Set up Readeck` takes the address from Storyteller, chooses good settings, and signs in with a password or a code. (1.3.8)

## Pictures

<img src="images/library.png" height="400" alt="Library: nine covers with the progress of each book" /> <img src="images/highlights.png" height="400" alt="A page of Moby-Dick with two highlights" />

_`Library`, and highlights that sync, in KOReader on a computer with test books._
