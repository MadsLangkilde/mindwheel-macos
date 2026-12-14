# CLAUDE.md

The `mindmill` Claude Code plugin (skills `mindmill:*`, installed as `mindmill@mindmill`) and its macOS app,
MindWheel. The CLI, bundle id `dk.langkilde.kb` and module names stay `kb`/`KB`. See `README.md` for what it does.

## Layout

- `scripts/kb.py`: the `kb` CLI everything else calls (KB entries, tracker, PRs, crew sessions, strategies).
- `skills/`, `hooks/`, `bin/`: the plugin. `strategies/`: built-in Build strategies (read-only in the app).
- `core/`: the Swift package the Mac app and the Windows engine host share (see `core/README.md`). `KBCore` is the
  testable logic; `KBEngine` is engine work without UI behind adapter protocols (`Adapters.swift`). Foundation only:
  anything Apple-only goes behind `#if canImport(…)` or an adapter.
- `macos/`: SwiftUI macOS app (`Sources/KB`): the UI, `AppModel`, and the macOS adapters. Depends on `../core`.
- `branding/`: the MindWheel brand kit (`BRAND.md`: name, colours, use). `macos/build.sh` makes the Mac icon from
  `branding/app-icons/macos/AppIcon.appiconset`. Its teal is the brand colour (`AppTheme.brand` on the Mac).
- The phone apps and the Windows app are separate projects: `~/projects/mindwheel-android`, `~/projects/mindwheel-ios`,
  `~/projects/mindwheel-windows`. `docs/remote-api.md` is the contract with the phones and `docs/engine-host.md` with
  the Windows shell; a protocol change here must keep the Android and iOS apps working. Each app keeps its own logic.
- Keep the apps aligned: a change asked for without naming a platform goes to all of them. Windows matches the Mac
  app's features, iOS matches the Android app's. A change that names a platform stays there.
- The knowledge base it manages is `~/knowledgebase` (split layout: `shared/`, private `<scope>/` folders, and team
  knowledge in each repo's `knowledgebase/`; see `kb layout show`). Never write test data there or in those repos.

## Build, test, install

- Shared code: `swift test` in `core/`. Put logic that can be tested in KBCore (or KBEngine) and cover it there.
- App: `swift build` and `swift test` in `macos/`.
- CLI: `python3 -m unittest tests.test_kb` from the repo root.
- Install only when the user says "install", and only while MindWheel is closed (`pgrep -fl "Applications/(MindWheel|Mindmill|KB).app"`):
  `./build.sh --install` in `macos/`, then confirm with
  `cmp build/MindWheel.app/Contents/MacOS/MindWheel ~/Applications/MindWheel.app/Contents/MacOS/MindWheel`.
- Commit or push only when asked.

## UI rules (the user's, non-negotiable)

- Nothing is ever cut off or squeezed at any width. Pill and chip rows wrap whole pills (`ChipRow`/`FlowLayout`),
  never scroll sideways. Cards decide by their own width (`AdaptiveCardLayout`), never a fixed threshold.
  Check every view at ~350 pt wide.
- Lists and their empty states are top-aligned (`ListEmptyState`), never vertically centred.
- Nothing floats over content: no overlay bars or toasts. Bars go in the layout; messages go in `NoticeBar`.
- Keep session rows clean: actions go in the session header beside Strategy, in the same plain menu style.

## Writing

- KB ids and local paths never go into shared items (PBIs, PRs, replies).
- No comments that restate code.
