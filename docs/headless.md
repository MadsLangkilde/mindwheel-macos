# Running MindWheel without a laptop: evaluation

Phones reach MindWheel through the Mac that runs it, so a closed or travelling laptop takes them offline. This note
looks at running the engine on an always-on machine the user owns. Nothing here changes how the Mac app or the
Windows app work today; anything built from it would be a separate, optional host.

## What already works

- **An always-on Mac** (a Mac mini, or a desk Mac) runs the normal app with Settings → General → **Keep running when
  the window is closed** and Settings → Remote → **Stay reachable with the lid closed**. That needs no new code.
- **The engine without a UI exists.** `~/projects/mindwheel-windows/engine` (`mindwheel-engine`) is KBEngine behind
  a loopback WebSocket, with `--stay` (never exit when idle) and `--phones`. It builds and its tests pass on macOS as
  well as Windows. KBCore and KBEngine are Foundation-only: Apple frameworks sit behind `#if canImport(…)` (CryptoKit
  falls back to a portable SHA-256, URLSession comes from FoundationNetworking).

## Linux: what's missing

| Piece | Today | On Linux |
|---|---|---|
| Phones' TLS (self-signed certificate the phones pin) | Network.framework on the Mac; the WinUI shell's TLS front on Windows | No TLS in Foundation. Either add swift-nio-ssl to a Linux-only host target, or let a TLS front the user runs (Caddy, stunnel) terminate it with the pinned certificate, as the Windows shell does |
| The loopback WebSocket server (`Socket.swift`) | Darwin and WinSock branches | A Glibc branch: small, the same BSD socket calls |
| Watching the KB for changes (`DirectoryWatcher`) | FSEvents / ReadDirectoryChangesW | inotify, or polling every few seconds |
| Secrets | File store (Mac), Credential Manager (Windows) | `FileSecretStore` works as it is (0600 file in a 0700 folder) |
| Push notifications to phones | APNs key on the Mac | Works if the user puts their APNs key on that box; there is no relay |
| Claude Code, `kb` (Python) | | Both run on Linux |
| Meetings, voice, screen reading, Terminal handoffs | Mac only | Left out on purpose: they need a person at the machine |

## Recommendation

Feasible, with moderate effort (the TLS front is the only real piece of work) and low risk to what exists, as long as
it stays a separate host target that reuses KBEngine and moves nothing. Order, if wanted: Glibc sockets and a polling
watcher first (the engine then runs on Linux for desktop clients over SSH tunnels or Tailscale), then the phones' TLS.
Using the engine host on an always-on Mac needs nothing new and is the lowest-risk option today.

## Phones offline: design, not built

Both phone apps keep what each screen loaded last while the Mac is away, but only in memory. A read-only cache that
survives a restart would store the JSON answers of read methods (`today.get`, `followups.list`, `entry.get` and the
like) on the phone, keyed by method and parameters, and answer from it while disconnected, with a line saying when it
was loaded. Writes stay online-only. It needs no protocol change (`docs/remote-api.md` stays as it is) and the same
change in the Android and the iOS app. It touches every screen's loading path, so it should be built when it can be
tried on devices.
