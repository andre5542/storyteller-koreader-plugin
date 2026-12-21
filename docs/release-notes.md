# Release notes

## Unreleased

- A one-off failure while checking that a book matches the server (a dropped connection, a server error, the file changing during the check) is tried again after 2 and then 5 seconds before "Failed to verify Storyteller book" shows. Timeouts, a missing book and sign-in errors are not retried.
- The one-byte file check waits up to 60 seconds for the server to start answering, instead of 10. The server reads the whole file to hash it before it answers, which can take longer than that for a big read-aloud book, more so through a relay or a phone hotspot. Downloads already waited 15 seconds, which is why a book could download but not sync.
- The log (`koreader/settings/storyteller.log`) now says which step of the check failed and why.

## 1.1.2

Version `1.1.2` fixes false “older Storyteller file version” warnings after server library scans. When the same asset's timestamp changes, the plugin requests one byte of the server file to check its full-file SHA-256 header and size. Identical files keep their reading progress and receive the verified metadata timestamp; changed files still require a new download. This applies when opening from the library, syncing in the reader, and syncing on close. Failed verification remains retryable and does not certify a file as current.

This update fixes nullable API responses in SimpleUI, server/account changes, progress conflicts, offline retries and pending progress, download integrity, and encoded EPUB resource references. See the [full audit and remaining limitations](compatibility-audit-2026-10-02.md) and [regression test instructions](../tests/README.md).

## 1.1.0-alpha

- Network requests run in background subprocesses for linking, browsing, downloads, and syncing. Downloads have a Cancel button and allow up to 30 minutes while retaining the connection timeout. SimpleUI can use the new optional async entry point with the adapter below; the existing API methods remain compatible.
- Settings and sidecar writes check write, flush, fsync, close and rename results. Failed sidecar updates remain retryable in memory while KOReader is running, and storage errors are reported.
- Book replacements stage their new metadata before committing the EPUB. Interrupted metadata commits recover on the next open or browse. No old-book backup is created.
- Requests for a closed document or changed account cannot apply stale results. Acknowledging an earlier upload preserves page turns recorded during that request.

The intentional backward-progress protection and 15-second suppression after applying a server position are unchanged. No KOReader core files or HTTP/TLS verification policy were changed. A storage failure can still prevent persistence across a crash or power loss; keep KOReader open until the storage problem is resolved.

## SimpleUI background loading

Install [SimpleUI `v2.7.1-storyteller.3`](https://github.com/xrishox/simpleui.koplugin/releases/tag/v2.7.1-storyteller.3) alongside this release. It includes background library loading, cancellation, and the exit fix; no manual patch is needed. The background-loading integration in `v2.7.1-storyteller.2` remains compatible.

For users staying on the previous SimpleUI release:

The released SimpleUI fork `v2.7.1-storyteller.1` remains compatible with this companion. Its library screen requires a small adapter to load in the background and cancel a request when closed. The companion ZIP does not replace SimpleUI files automatically.

The [adapter patch](simpleui-background-loading.patch) is included for that exact SimpleUI version. Apply it from a checkout of `xrishox/simpleui.koplugin`:

```sh
git apply --check /path/to/Storyteller-Koreader-Plugin/docs/simpleui-background-loading.patch
git apply /path/to/Storyteller-Koreader-Plugin/docs/simpleui-background-loading.patch
```

With KOReader closed, copy the resulting `screens/sui_storyteller.lua` to the same location in the installed `simpleui.koplugin` folder. If the patch is already applied, no further change is needed. The adapter also works with older companion versions.
