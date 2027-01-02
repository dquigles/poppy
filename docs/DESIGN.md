# Poppy — Design

This file is the source of truth for the implementation. If the design changes, update this file in the same commit.

## 1. Product

Poppy is a native macOS utility. A small Liquid Glass "pill" floats in a screen corner, always on top, on every Space (including other apps' fullscreen Spaces). Clicking it animates it open into a larger glass panel containing a real terminal (PTY) running a configurable CLI agent (default `claude`). It never activates itself, so the app underneath stays frontmost and stays fullscreen. No Dock icon.

## 2. Toolchain and package

- Toolchain: Xcode 26.2, Swift 6.2.3, macOS 26 SDK. Built with SwiftPM (`swift build` / `swift run`), no .xcodeproj. The dev machine is Intel (x86_64).
- `Package.swift`:
  - `swift-tools-version: 6.2`, package name `poppy`.
  - `platforms: [.macOS(.v14)]`.
  - One `.executableTarget(name: "poppy")` at `Sources/poppy/`, and a `.testTarget(name: "poppyTests")` at `Tests/poppyTests/` (Swift Testing, `@testable import poppy`, same default isolation; §12.2).
  - `swiftSettings: [.defaultIsolation(MainActor.self)]`. Every type/function not marked otherwise is `@MainActor`. If this setting proves unworkable, remove it, annotate UI types `@MainActor` explicitly, and record the change in PROGRESS.md.
  - Swift language mode 6 (the default for tools 6.2).
  - Dependency, from M5: `.package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.20.0")`, product `SwiftTerm`. Tag `v1.20.0` exists; its APIs were checked (§9).
  - Dependency, for updates (§12.4): `.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")` (2.10.1 resolved), product `Sparkle`, a binary `Sparkle.framework`. The executable is linked with the rpath `@executable_path/../Frameworks` (`linkerSettings`, `unsafeFlags`, allowed in a root package), where both bundling scripts copy it.
- Liquid Glass APIs are gated by `if #available(macOS 26, *)`.

### Concurrency rules
- These are `nonisolated`:
  - value types used with Codable (`Config`, `PanelState`), `HotKeyCombo` with its nested `Key` table, `Harness` (§7.11), `AgentProfile` (§9.5), and `AgentStatus` / `StatusHooks` (§9.6), `ChildProcess`, `UsageWindow` / `UsageReport` / `UsageError` and the `ClaudeUsage` / `CodexUsage` / `AntigravityUsage` fetchers (§9.7, §9.12, §9.13; all run in a `Task.detached` since each blocks on its CLI, and results are applied on the main actor)
  - `appLog` (§4)
  - the Carbon C handler (§11)
- Code on the main thread that is not statically main-actor (the bodies of `NSAnimationContext` completion handlers, `Timer` block closures, `NotificationCenter` block observers with `queue: .main`, and the Carbon handler) wraps its body in `MainActor.assumeIsolated { … }`. Never capture non-Sendable parameters (raw pointers, `Notification`) inside that closure; extract Sendable values first.
- SwiftTerm has no actor annotations. Its callbacks arrive on `DispatchQueue.main` (the `LocalProcess` default). Import it with `@preconcurrency import SwiftTerm`, and declare the conformance as `extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate`.

## 3. File layout and ownership

```
Package.swift
Sources/poppy/
  main.swift                        entry point (or the `poppy` shell command's client, §9.9)
  App/LaunchRequest.swift           LaunchRequest: changes asked for by the shell command or a folder (§9.9)
  App/CommandLineClient.swift       `poppy [options] [directory]`: parses flags, hands a request to the app (§9.9)
  Log.swift                         appLog()
  App/AppDelegate.swift             creates and owns everything; quit/cleanup
  App/AppVariant.swift              Poppy or Poppy Dev (§12.1)
  App/PillManager.swift             the pills: most recent, one open at a time, hotkey target, `poppy` routing, menu bar menu, shared settings, layout (§7.18)
  App/DebugHook.swift               Poppy Dev only: scripted control and state for scripts/test-*.py (§12.2)
  App/LiquidDrag.swift              the Liquid Glass side of dragging rows and pills, DragPointer (§7.19)
  App/LaunchAtLogin.swift           Launch at login through SMAppService.mainApp (§4)
  App/Updater.swift                 Sparkle updates, only in a downloaded Poppy; Check for Updates… (§12.4)
  Config/Config.swift               Config (config.json) + PanelState (state.json) load/save
  Window/GlassPanel.swift           NSPanel subclass
  Window/PanelController.swift      state machine, frames, animation, observers, Poppy menu (§7.10)
  Window/LiquidOverlay.swift        the liquid overlay window, glass shapes on springs (§7.19)
  Views/GlassBackgroundView.swift   NSGlassEffectView / NSVisualEffectView fallback
  Views/PillView.swift              collapsed content: click vs drag, right-click
  Views/HarnessLogo.swift           Harness detection + logo loading (§7.11)
  Views/ExpandedView.swift          ExpandedView + HeaderView (drag, title, rename) + contentHost + ConfirmView (§7.17)
  Views/SidebarView.swift           the sidebar: folders, session and chat rows, rail, resize edge, RenameField (§7.17, §7.22)
  Views/SidebarGroup.swift          sessions and chats by folder (§7.22)
  Terminal/ChatHistory.swift        Claude Code's past conversations, from its transcripts (§7.22)
  Terminal/TerminalSession.swift    TerminalSession + PoppyTerminalView
  Terminal/TerminalLook.swift       the terminal's font, colors, opacity and cursor from the settings (§9.1)
  Terminal/ShellEnvironment.swift   builds executable/args/env for the child (and the agent probe)
  Terminal/AgentCatalog.swift       AgentProfile, the agent list and the installed-CLI probe (§9.5)
  Terminal/AgentStatus.swift        AgentStatus + StatusHooks installers (§9.6)
  Terminal/Attachments.swift        images and files into the agent: paste, drop (§9.10)
  Terminal/ChildProcess.swift       posix_spawn helper for short-lived helpers (the agent probe, Codex usage)
  Usage/UsageMonitor.swift          UsageReport + UsageMonitor: which source, when to fetch, staleness (§9.7)
  Usage/UsageSources.swift          Claude (OAuth endpoint) and Codex (app-server) fetchers (§9.7)
  Views/UsageBar.swift              the expanded view's usage footer (§7.9) and the ring's formatting helpers
  Views/SettingsView.swift          the settings page in the expanded view, HotkeyField, first-mouse controls (§7.9, §11.2, M22)
  Views/IntroView.swift             the first-run intro's pages on the settings page, IntroModel, IntroChecks (§9.15)
  Hotkey/GlobalHotKey.swift         Carbon hotkey wrapper (register/unregister)
  Hotkey/HotKeyCombo.swift          key table: parse, config string, display, validity (§11.1)
  Hotkey/HotKeyManager.swift        owns a hotkey and its current combo; recording for the settings page (§11)
  Act/ActController.swift           Act on Selection: the hotkey's flow, the session, `poppy-act` requests (§9.14)
  Act/SelectionCapture.swift        reads the selection and the window's controls (Accessibility); KeyInput, ClipboardSnapshot (§9.14)
  Act/ActPrompt.swift               the session's first message; ActPlan (§9.14)
  Act/ActClient.swift               `poppy-act` (the `--act` client mode) and ActRequest (§9.14)
  Threads/ThreadController.swift    chats' threads: requests, reports, instructions for the agent (§9.19)
  Threads/ThreadClient.swift        `poppy-thread` (the `--thread` client mode) and ThreadRequest (§9.19)
  Threads/ThreadWorktree.swift      a thread's git worktree and branch (§9.19)
  Act/ActionRunner.swift            carries out actions: AXPress, AXValue, focus + paste (§9.14)
Resources/Info.plist                used only by scripts/bundle.sh (not a SwiftPM resource)
Resources/Logos/*.png               harness + Poppy logos, black on transparent (§7.11); src/*.svg are their sources, src/LICENSE-lobe-icons their license
scripts/render-logos.swift          renders Resources/Logos/src/*.svg to the PNGs
scripts/bundle.sh                   builds build/Poppy.app
scripts/release.sh                  builds the downloadable DMG and its appcast (§12.3)
.github/workflows/release.yml       a v* tag: release.sh, then a GitHub release (§12.5)
scripts/test-sessions.py            scripted session tests against Poppy Dev (§12.2)
scripts/test-pills.py               scripted tests for several pills; restarts Poppy Dev (§12.2)
scripts/test-drag.py                scripted tests for dragging between pills; restarts Poppy Dev (§12.2)
docs/DESIGN.md, docs/PROGRESS.md
```

Ownership: strong references go downward; back-references are `weak`.
- `AppDelegate` owns `config: Config` (the launch copy), `manager: PillManager` (M25; it owns the `[PanelController]`, one per pill, in creation order; M4–M24 `AppDelegate` owned the one `controller`, and M5–M23 the one `session: TerminalSession`), `hotKeys: HotKeyManager` (from M10; M6–M9 held a `GlobalHotKey` directly), `actHotKeys: HotKeyManager` and `act: ActController` (M28, §9.14), and `statusItem: NSStatusItem` (from M8; the item is removed from the menu bar when deallocated, so it must be retained).
- `PanelController` is `final class PanelController: NSObject`; menu actions are `@objc` methods.
- `PanelController.init(manager:saved:frame:)` (M25; `init(config:)` M24, `init(config:session:)` M4–M23; M2–M3 use a temporary `init()` with no arguments and a hard-coded title `claude`):
  - It has an `unowned let manager: PillManager`; `config`, `recentDirectories`, `pillDiameter`, `agents` and `hotKeys` are the manager's (computed properties), so every pill shares them.
  - It creates and owns the `GlassPanel`, `GlassBackgroundView`, `PillView` and `ExpandedView`.
  - It creates one session per `SavedPill.sessions` entry (`makeSession`), starts every agent (the non-selected ones attached and detached at once) and keeps the selected one in `expandedView.contentHost`. It owns `sessions: [TerminalSession]` (never empty; the last one closing removes the pill) and `selectedIndex` (§7.17).
  - (Before M5 there was no session and a placeholder text field stood in for the terminal; it was removed in M24.)
- `PillView` and `HeaderView` have a `weak var controller: PanelController?`. On right-click they call `controller.showContextMenu(event:in:)`.
- `PillManager` owns the `AgentCatalog` (M12, §9.5; per pill until M24). Each `PanelController` owns a `UsageMonitor` (M15, §9.7), whose cache is app-wide since M25.
- `TerminalSession` owns the current `PoppyTerminalView` and keeps its own `config` copy (M12).
  - It exposes `var focusView: NSView?`, which is the current terminal view. `PanelController` reads it whenever it needs a first responder.
  - `focusTarget` is the close question if one shows, else the settings page if it shows, else the selected session's terminal.
- `PoppyTerminalView` has a `weak var session: TerminalSession?`.

Files are introduced in the milestone that needs them (§13).

## 4. Entry point and app lifecycle

- `main.swift` is top-level code (main-actor isolated). From M16 it first checks whether the first argument is `--cli`; if so it runs the `poppy` shell command's client instead of the app and exits with its status (§9.9):
  ```swift
  if CommandLine.arguments.dropFirst().first == CommandLineClient.flag {
      exit(CommandLineClient.run(Array(CommandLine.arguments.dropFirst(2))))
  }
  let app = NSApplication.shared
  let appDelegate = AppDelegate()      // global strong ref; app.delegate is weak
  app.delegate = appDelegate
  app.setActivationPolicy(.accessory)
  app.run()
  ```
- No `@main` anywhere. No main menu is created.
- `applicationDidFinishLaunching`:
  1. `appLog("Poppy started (pid N)")`.
  2. Load the config (§8.1). Delete stale request files (`LaunchRequest.removeStaleFiles()`, M16). If requests from the `poppy` command arrived during launch (`pendingRequests`, §9.9), take `command` and `cwd` from them (the last one wins) and save both, so the agent starts there once.
  3. Create the `PillManager` (M25), which restores the saved pills (§8.2) or one pill from `config.command`/`cwd`; each shows itself with `orderFrontRegardless()`. (With a saved layout, step 2's `command`/`cwd` are only the defaults for new sessions.)
  4. Create the `HotKeyManager` (M10+; §11), which registers the hotkey, and set `manager.hotKeys`.
  5. Create the menu bar item (M8+, §7.12) with `manager.statusMenu`.
  6. Poppy Dev only: start the debug hook (§12.2).
  7. Apply the pending requests in order (`manager.apply`, M16, §9.9), then clear them.
- `NSApp.activate` and `NSRunningApplication.activate` are **never** called, with two exceptions: Choose Folder… (M16, §9.8) activates Poppy while the folder picker is open, and the quit question (M27, below) while it shows; both then give activation back to the previous app. The intro (M29, §9.15) is not an exception: it's a page in the non-activating panel, like Settings.
- After the steps above, launch shows the intro (§9.15) 0.5 s later if `introShown` is false, or on its permissions page if launched with `--intro-permissions`.
- `applicationWillTerminate`: `manager.terminateAll()`: saves the layout, then every session's `terminateChild()` in every pill (§9.4).
- Quitting: the Poppy menu's Quit (context menu or menu bar item, §7.10) calls `NSApp.terminate(nil)`. Under `swift run`, Ctrl-C in the launching shell also quits (default SIGINT; no handler).
- **Confirm before quitting** (M27, `confirmQuit`, default on): `applicationShouldTerminate` returns `.terminateNow` unless the setting is on and some session is `working` or `waiting` (`manager.busySessionCount`), and always for a quit Apple event that carries `kAEQuitReason` (logout, restart, shutdown are never blocked). Otherwise it returns `.terminateLater` and, on the next turn, shows a standalone `NSAlert` ("Quit Poppy?", "N agents are still working.", Quit / Cancel) at `.statusBar + 1` with `[.moveToActiveSpace, .fullScreenAuxiliary]`. Poppy is activated only while it shows (the second activation exception, like Choose Folder…, §9.8); on Cancel activation goes back to the previous app. Then `reply(toApplicationShouldTerminate:)`. Logs `quit: asking (N busy)` / `confirmed` / `cancelled`. Separate from the close-a-busy-session question (§7.17), which always asks.
- **Launch at login** (M27, `App/LaunchAtLogin.swift`): a switch on the settings page backed by `SMAppService.mainApp` (`register()` / `unregister()`), not stored in config.json. Its state is read each time the page refreshes (the user can change it in System Settings → General → Login Items). `.requiresApproval` shows the switch on with the note "Allow Poppy in System Settings → Login Items." and an "Open Login Items" button (`SMAppService.openSystemSettingsLoginItems()`). Disabled, with a note, in Poppy Dev ("Not available in Poppy Dev.", so the dev build is never registered) and without an app bundle (`swift run`).

### Logging
`Log.swift`: `nonisolated func appLog(_ message: String)` writes `"[Poppy] " + message + "\n"` as UTF-8 to `FileHandle.standardError`. No os_log.

## 5. The panel (`GlassPanel: NSPanel`)

Each pill is one Poppy panel (M25, §7.18; before that there was one for the app's whole lifetime). It is never closed, only resized, until its last session closes, when it's ordered out and dropped. (M10–M21 the hotkey recorder was a separate, short-lived `GlassPanel`; since M22 it's a field on the settings page, §11.2.)

```swift
super.init(contentRect: rect,
           styleMask: [.borderless, .nonactivatingPanel],
           backing: .buffered, defer: false)
```
The style mask must be passed to `init`. Then:

| Property | Value |
|---|---|
| `level` | `.statusBar` is set, but `isFloatingPanel = true` (set after it) resets it to `.floating` (3), so every panel really runs at `.floating` (found in M26 by listing the window levels; it works over fullscreen apps with `.fullScreenAuxiliary`, so it's left as is) |
| `collectionBehavior` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]` |
| `hidesOnDeactivate` | `false` |
| `isFloatingPanel` | `true` |
| `becomesKeyOnlyIfNeeded` | `false` |
| `isOpaque` | `false` |
| `backgroundColor` | `.clear` |
| `hasShadow` | `true`. On macOS 26 the window shadow also draws the bright rim around the glass (verified side by side against Spotlight: without it the glass looks flat). |
| `isMovableByWindowBackground` | `false` |
| `isMovable` | `false` (no system titlebar drag while titled; drags are manual, §7.8–7.9) |
| `animationBehavior` | `.none` |
| `isReleasedWhenClosed` | `false` |

Overrides:
- `var allowsKey = false` (stored). `canBecomeKey` returns `allowsKey`.
- `canBecomeMain` returns `false`.
- `performKeyEquivalent(with:)` (§6.2).
- `sendEvent(_:)` and `ignoreKeys(for:)`: the auto-open key guard (M14, §7.15).

The Poppy panel is shown with `orderFrontRegardless()` only; `makeKeyAndOrderFront` is used only in the expanded state (§6.1).

**Titled while expanded.** `titlebarAppearsTransparent = true` and `titleVisibility = .hidden` are set once in `init`. `GlassPanel.setTitledChrome(_:)` adds `[.titled, .fullSizeContentView]` at the start of `expand()`. AppKit recreates the three standard (traffic-light) buttons when a titled window's style mask changes (observed for `.titled` and `.resizable`), so `GlassPanel` overrides `styleMask` with a `didSet` that hides them again after **every** change, whatever made it. It removes them, and `.resizable` (added after the expand animation, §7.13), in the collapse frame-animation completion. `zoom(_:)` is a no-op (§7.13). Reason: as a borderless *key* window on macOS 26, the panel got a square hairline outline along its bounds, outside the rounded glass. A titled window gets a real rounded window shape, so the key outline and shadow follow the glass. This was verified with a scratchpad experiment in three modes: borderless (square), borderless without shadow while key (no rim), and titled (correct). The pill stays borderless, because its shadow follows the capsule's alpha and a titled window's system corner radius wouldn't match the capsule.

**Shadow shape.** `GlassPanel.refreshShadow()` calls `invalidateShadow()` now and again via `DispatchQueue.main.async` (the glass renders its new shape a pass later; a shadow computed too early came out square around the expanded panel). It is called from `becomeKey()`/`resignKey()` overrides (key windows use a stronger shadow), in every frame-animation and fade completion, and after every drag end. The expand/collapse steps in §7.7 that say `invalidateShadow()` mean `refreshShadow()`.

### Observers (in `PanelController`)
These and the three live-resize observers (§7.13) are selector-based (`addObserver(self, selector:…)`), so they unregister automatically; no `deinit` cleanup is needed.
- `NSWorkspace.shared.notificationCenter`, `NSWorkspace.activeSpaceDidChangeNotification`: call `panel.orderFrontRegardless()`. Key status is not changed. From M18 it then also calls `reveal()` if a reveal is armed and the panel is visible (§7.16).
- `NotificationCenter.default`, `NSWindow.didChangeOcclusionStateNotification` for the panel (M18): arms and plays the reappearance animation (§7.16).
- `NotificationCenter.default`, `NSApplication.didChangeScreenParametersNotification`: re-clamp (§7.4). If `isAnimating`, set `needsReclamp = true` instead; the final completion of expand/collapse (where `isAnimating` becomes false) runs the re-clamp if `needsReclamp`, then clears it.

## 6. States and focus

`PanelController.state: State`, where `enum State { case collapsed, expanded }`, plus `isAnimating: Bool`. The only transitions are `expand()` and `collapse()`. Each is a no-op if already in the target state or while `isAnimating`.

**While `isAnimating`, ignore:**
- all left-mouse handling in `PillView` / `HeaderView` (click, drag)
- clicks outside the panel (the monitor isn't installed while animating; §6.3)
- the hotkey

Right-click menus still work.

### 6.1 Key focus
- **Collapsed:** `allowsKey = false`. The pill never becomes key. `PillView.acceptsFirstMouse(for:)` returns `true`.
- **Expand** (§7.6 sequencing):
  1. Set `allowsKey = true` at the start.
  2. When the frame animation finishes, call `panel.makeFirstResponder(focusTarget)`, then `panel.makeKeyAndOrderFront(nil)` (or only `orderFrontRegardless()` for an unfocused auto-open, §7.15).
     - `focusTarget` is `session?.focusView ?? placeholderField`.
- **Collapse:** before the animation starts:
  1. `panel.makeFirstResponder(nil)`
  2. `allowsKey = false`
  3. `panel.orderOut(nil)`
  4. immediately `panel.orderFrontRegardless()`

  This drops key status so the underlying app's window gets keyboard input again.
  - **Acceptable fallback if M4 shows otherwise:** the user clicks the underlying app to restore typing. Record this as a known issue. Do not call `activate`.
- Clicking another app, the desktop or another menu bar item while expanded collapses the panel (§6.3).
- Switching apps without a click (e.g. ⌘Tab) leaves the panel expanded but not key. Clicking inside it makes it key again, and the hotkey refocuses it (§11).

### 6.2 Key equivalents
The app is never active and has no main menu, so menu key equivalents never fire.

`GlassPanel.performKeyEquivalent(with:)` first returns true for anything while the auto-open key guard is active (§7.15). Otherwise it handles only events where both hold:
- `event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command]`
- `event.charactersIgnoringModifiers?.lowercased()` is one of:

| Key | Action sent with `NSApp.sendAction(_:to: nil, from: self)` |
|---|---|
| `c` | `#selector(NSText.copy(_:))` |
| `v` | `#selector(NSText.paste(_:))` |
| `a` | `#selector(NSResponder.selectAll(_:))` |
| `,` | `onToggleSettings` (opens or closes the settings page, §7.9; M22), returns true |
| `t` | `onNewSession` (M24, §7.17), returns true |
| `w` | `onCloseSession` (M24), returns true |
| `1`–`9` | `onSelectSession(n − 1)` (M24), returns true |
| `=`, `+`, `-`, `0` | `onZoom(1 / 1 / −1 / 0)` (M27, §9.1): the terminal font size up, down, or back to 13 pt; also with Shift (⌘+ is ⌘⇧= on most layouts); returns true |

PanelController ignores ⌘T, ⌘W and ⌘1–9 while the settings page shows or an animation runs; during the close question ⌘W is ignored and ⌘T / ⌘1–9 cancel it (§7.17).

It returns the result of `sendAction`. While the settings page shows (`isShowingSettings`), a plain Esc, Return or keypad Enter (key codes 53, 36, 76) calls `onCloseSettings` and is consumed, in both `performKeyEquivalent` and `sendEvent`. Everything else, including Cmd-Q, goes to `super` (so it is not handled; quitting is via the menu). All non-command keys reach the first responder unchanged, so Esc, Ctrl-C and the rest reach the terminal. SwiftTerm's Mac `TerminalView` implements `open func copy(_:)`, `open func paste(_:)` and `override func selectAll(_:)` (checked in v1.20.0 source).

### 6.3 Click outside collapses (M9)
The panel collapses on a click outside it, or with the hotkey while it is key (§11). (M9 briefly had a Collapse menu item; the user removed it in M10. M27 brought back a way to fold without the click: the header's fold button and Collapse in the menu, §7.9, §7.10.)
- **Keep open** (M27): `foldsOnClickOutside` = `config.foldOnClickOutside` (default true; the Panel card's "Fold when clicking outside") and not `pinned`. When false the monitor isn't installed (`installClickOutsideMonitor` returns early) and `clickedOutside()` ignores it too; the panel stays open until the hotkey, the fold button, Collapse, or another pill expanding (one open at a time, §7.18). `clickOutsideChanged()` (the setting or the pin changed) removes the monitor, or installs it if expanded, not animating and key.
- **The pin** (per pill, `pinned`, saved as `SavedPill.pinned`, §8.2): the header's pin button toggles it (`togglePin`, logs `pin: on/off`). It lasts until unpinned: folding a pinned panel (hotkey, fold button) is allowed and it's still pinned next time. Hidden while `foldOnClickOutside` is off (it would do nothing). A pill made from a dragged row isn't pinned.
- `PanelController.clickOutsideMonitor: Any?` holds an `NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseDown, .otherMouseDown])` monitor. The handler (called on the main thread) runs `MainActor.assumeIsolated { self?.clickedOutside() }`.
- A global monitor only sees events delivered to **other** apps, so clicks inside the panel, on its right-click menu, or on Poppy's own menu bar item (§7.12) never collapse it. Mouse monitors need no Accessibility permission.
- **Installed** in expand's final fade completion, just before `finishAnimation()`, if the panel is key; otherwise when it first becomes key (M14, §7.15). Clicks during the expand animation are ignored.
- **Removed** at the start of `collapse()`, right after `state = .collapsed`, whatever triggered the collapse.
- `clickedOutside()`: if `state == .expanded && !isAnimating` and `!NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)`, call `collapse()`.
- Left clicks count on **mouse-up**, and not when released over the panel: dragging a file from Finder into the terminal starts with a mouse-down in Finder, and must not collapse the panel before the drop.
- The click itself still goes to the app that was clicked, which takes keyboard focus as usual.

## 7. Geometry, animation, drag

### 7.1 Sizes
| | Size | Corner radius |
|---|---|---|
| Collapsed pill | a circle, diameter 36 / **44** / 56 pt by preset (§7.14; 168 × 44 before M11) | diameter / 2 |
| Expanded panel | **760 × 480** pt by default, user-resizable, min 480 × 300 (§7.13) | 20 |

The screen margin is 16 pt from `visibleFrame`.

### 7.2 Screen selection
`screen(for rect:)` returns, in order:
1. the screen whose `frame` contains the rect's center
2. the screen with the largest intersection with the rect
3. `NSScreen.main`
4. `NSScreen.screens[0]`

Screens are compared by `deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]` (as `NSNumber`), never by object identity.

`screenWithMouse()` = the first screen where `NSMouseInRect(NSEvent.mouseLocation, screen.frame, false)`, else `NSScreen.main`.

### 7.3 Default position
Bottom-right of a screen's `visibleFrame`: pill origin = `(maxX − 16 − pillWidth, minY + 16)`, with `pillWidth` the current diameter (§7.14). At launch the screen is `NSScreen.main`. A new pill (M25, `PillManager.freeFrame`) starts there and steps left by diameter + 12 pt while it would overlap another pill's `pillFrame` (grown by 6 pt), then up a row from the right; if the screen is full it overlaps at the default position.

### 7.4 Clamping
`clamp(frame, in screen)` shifts the frame so it lies inside `visibleFrame.insetBy(dx: 8, dy: 8)`. Frames are never shrunk: if a frame is larger than that area, it is aligned to the area's top-left corner (`minX`, `maxY`) and allowed to overflow. This is decided **per axis**: an axis that fits is shifted normally; an axis that overflows is aligned (x to `minX`, y so that `maxY` matches). The `ExpandedView` (§7.7) is therefore never clipped by clamping. (Only the expand-time fit, §7.13, ever shrinks it, before clamping.) It is applied:
- **To the computed expanded frame**, using the screen chosen from the pill frame.
- **To the restored pill frame at launch.**
- **On every drag move and at drag end** (pill and header, §7.8–7.9).
- **On a screen-parameter change:**
  - Collapsed: clamp the pill frame.
  - Expanded: clamp the current expanded frame in `screen(for: currentExpandedFrame)`, then recompute `pillFrame` from it (§7.6).

  If the frame actually changed, save the state (§8.2).

### 7.5 Anchor corner
`anchor: Anchor` is computed at the start of each `expand()`:
- Compare the pill's center with the center of `screen(for: pillFrame).visibleFrame`.
  - The left half gives a left anchor; the right half gives a right anchor.
  - The bottom half gives a bottom anchor; the top half gives a top anchor.
- The anchor is kept until the next expand.

The expanded frame keeps that corner of the pill fixed (bottom-right means `maxX` and `minY` are fixed, top-left means `minX` and `maxY`, and so on). Then it is clamped.

### 7.6 Collapsed frame after moving the expanded panel
`PanelController` stores `pillFrame`. `collapse()` recomputes the target `pillFrame` from the **current** expanded frame, using the stored anchor. For example, with a bottom-right anchor, the pill's `maxX` = the expanded frame's `maxX`, and the pill's `minY` = the expanded frame's `minY`.

### 7.7 View hierarchy and animation
- Hierarchy:
  - `panel.contentView` = `GlassBackgroundView` (autoresizing `[.width, .height]`).
  - Inside `GlassBackgroundView.contentView`:
    - `PillView` fills it (autoresizing `[.width, .height]`).
    - `ExpandedView`.
- `ExpandedView` keeps its own size during every animation and during a live resize, so the terminal is resized only when its size is deliberately set: during and at the end of a user resize (coalesced, §7.13), or, while hidden at the start of an expand, when the saved size doesn't fit the screen. Its size is `expandedSize` (760 × 480 by default).
  - At the start of each expand, its origin is placed so that its anchor corner matches the container's anchor corner.
  - Its `autoresizingMask` is set to keep it attached to that corner:

    | Anchor | Horizontal | Vertical |
    |---|---|---|
    | left | `.maxXMargin` | — |
    | right | `.minXMargin` | — |
    | bottom | — | `.maxYMargin` |
    | top | — | `.minYMargin` |

    Example: bottom-right means origin `(containerWidth − width, 0)` and mask `[.minXMargin, .maxYMargin]`.
  - The window clips it while the window is smaller. When fully expanded, its frame is exactly the container bounds.
- Animation constants:
  - Frame animation: 0.30 s, `CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)`.
  - Fades: 0.12 s, default timing.
- Frame animation call: `NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.30; ctx.timingFunction = …; panel.animator().setFrame(target, display: true) }, completionHandler: { MainActor.assumeIsolated { … } })`.
- Fades use their own nested `runAnimationGroup` on `view.animator().alphaValue`.

**Expand:**
1. `isAnimating = true`.
2. Compute the anchor, fit the ExpandedView's size to the screen (§7.13), and compute the target frame.
3. Set the glass `cornerRadius = 20`.
4. Hide `PillView` (`alphaValue = 0`, `isHidden = true`).
5. Position `ExpandedView` and set its mask. Set `alphaValue = 0`, `isHidden = false`.
6. Animate the frame. In its completion:
   1. `panel.setResizable(true)` and set `contentMinSize` (§7.13); `invalidateShadow()`.
   2. Focus (§6.1).
   3. Fade `ExpandedView` to 1.
   4. In the fade's completion: install the click-outside monitor if key (§6.3, §7.15), `isAnimating = false` (then retry a pending auto-open), and settle a waiting auto-open whose status moved on (§7.15).

**Collapse:**
1. Return if `panel.inLiveResize` (§7.13). `isAnimating = true`; `panel.setResizable(false)`.
2. Release focus (§6.1).
3. Compute `pillFrame` (§7.6).
4. `ExpandedView.alphaValue = 0`, `isHidden = true`.
5. Animate the frame to `pillFrame`. In its completion:
   1. Set the glass `cornerRadius = pillCornerRadius` (diameter / 2, §7.14).
   2. `invalidateShadow()`.
   3. `PillView.isHidden = false`.
   4. Fade `PillView` to 1.
   5. In the fade's completion, `isAnimating = false`.

The corner radius is set, not animated.

### 7.8 Drag (pill)
In `PillView`, ignored while `isAnimating`:
- **`mouseDown`:** record `startMouse = NSEvent.mouseLocation` and `startOrigin = window.frame.origin`, and set `dragging = false`.
- **`mouseDragged`:**
  - `delta = NSEvent.mouseLocation − startMouse`.
  - If not already dragging and `hypot(delta.x, delta.y) > 3`, set `dragging = true`.
  - While dragging, `window.setFrameOrigin` to `startOrigin + delta` clamped (§7.4) in the screen under the mouse (`screen(for:)` of the frame if none), so the window never goes past a screen edge, yet still follows the mouse onto another display.
- **`mouseUp`:**
  - If dragging: clamp in `screen(for: frame)`, update `pillFrame`, save state. Since M26, dropped onto another pill or an open panel it merges into it instead (§7.19).
  - Otherwise: `controller.expand()`.
- **`rightMouseDown`:** `controller.showContextMenu(event:in: self)`.

### 7.9 Expanded view
- **`HeaderView`:**
  - The top 28 pt of `ExpandedView`, with the same drag logic, except that `mouseUp` without a drag does nothing.
  - On drag end: clamp, recompute `pillFrame` (§7.6), save state.
  - `acceptsFirstMouse` returns `true`. Right-click shows the context menu.
  - Contents:
    - Centered title label: the selected **session's name** (M24, §7.17), which defaults to its working directory's name (`lastPathComponent`; `~` for home, `/` for root; M16–M23 always the directory name, §9.8; the user asked for no agent name, the pill's logo shows it). The header's tooltip (`setPath(_:)`) is the selected session's full `~`-abbreviated path. `beginRename(_:)` edits the title in place (§7.17). 12 pt system font, `secondaryLabelColor`, truncating in the middle, at least 8 pt from the buttons on either side. `setTitle(_:)` changes it on a directory change (§9.8).
    - **Folder menu from the title** (the user asked for it; no ⌄ beside the title, at their request): a click on the title (within 4 pt; a click, not a drag, `WindowDrag.end()` false; not on the settings page or while renaming) calls `onTitleClick` → `showDirectoryMenu(from:)`: a "Working Directory" section header, then `makeDirectoryMenu()` (the selected session's folder checked, the recents, Choose Folder…, §9.8), popped up under the title. Picking a folder changes the selected session's folder as the Working Directory menu does (`openDirectory`, one agent restart in the new folder). Not while animating or under the close question. Accessibility: the title is a pop-up button with the help "Working directory".
    - Since M27, two small borderless symbol buttons (`HeaderButton`, 22 pt, 11 pt symbols, `secondaryLabelColor`) at the right, 6 pt from the edge, 2 pt apart: the **pin** (`pin` / `pin.fill` while on; tooltip "Keep open when clicking outside" / "Pinned: stays open"; hidden while folding is off, §6.3) and **fold** ("–", `minus`, tooltip "Fold", always shown) → `collapse()`. The title keeps at least 8 pt from them (it stays centered and truncates). At the left, 6 pt from the edge: **＋** (`plus`, tooltip "New Session (⌘T)") → `newSession()`, and right beside it **⌄** (`chevron.down`, 16 pt wide) → the new-session menu (§7.17). Both always show, also with one session; the user asked for them here (they were at the sidebar's bottom before). While the settings page shows, all four buttons are hidden and Done takes the right ones' place. (The collapse button was removed in M9, §6.3; M24 briefly had a sidebar toggle on the left, replaced by the sidebar's resize edge.) `hitTest` returns the header itself for any point inside it, so the title also drags, except Done, the four buttons and a rename field, which get their own clicks.
- **`contentHost`** (`NSView`):
  - Its frame is `ExpandedView` bounds minus the header, inset 8 pt on the left (or starting at the sidebar's right edge while it shows, §7.17), right and bottom (above the usage footer when it's shown). The gap below the header is 0. `ExpandedView.layoutContent()` sets it, the settings page, the sidebar and the close question together when the footer or the sidebar width changes.
  - `wantsLayer = true`, `layer.cornerRadius = 10`, `layer.masksToBounds = true`, no background color.
  - Until M5 it holds the placeholder: an editable `NSTextField` filling its width at the top, with placeholder text "Type here to test focus".
- **`SettingsView`** (M22, `Views/SettingsView.swift`): the settings page, a sibling over `contentHost` with the same frame (kept in step by `setUsageVisible`), hidden unless shown. While it shows, the **header** (`HeaderView.setShowsSettings(true)`) reads "Settings" (styled like the directory name, no tooltip) in place of the directory name, with a small Done push button 10 pt from its right edge (`hitTest` gives Done its own clicks; the rest of the header still drags). A directory change meanwhile updates the saved title, shown when the page closes. The page is an `NSScrollView` (no background, scroller only when needed) laid out like System Settings: a vertical stack, 12 pt from the top, 20 pt from the sides, at most 620 pt wide and centered, of rounded **cards** (`SettingsCard`: 10 pt continuous corners, `labelColor` at 5 % fill and a 0.5 pt 6 % border, resolved per appearance in `updateLayer`) 20 pt apart, each preceded (except the first) by a **section header** (13 pt bold `labelColor`, optional 11 pt description, 8 pt above its card). Each **row** is at least 38 pt high: the title (13 pt `labelColor`; `tertiaryLabelColor` while its control is disabled) with an optional description under it (`SettingsLabel`, 11 pt secondary, wrapping at its laid-out width) 10 pt from the left, the control 10 pt from the right, both vertically centered; inset hairlines (`NSBox` separators, 10 pt in from each side) between rows. Cards, top to bottom: (no header) Agent, Working directory, Hotkey, Hotkey opens (M25); **Pill**: Pill size, Usage meters, Agent status; **Auto-Open** (description "Opens the panel by itself when the agent needs you.", or "Needs Agent status, above."): When the agent needs input, When the agent is done, Take keyboard focus; **Panel** (M27): Glass (Automatic / Light / Dark, §10), Fold when clicking outside, Fade when not focused, Faded opacity (dimmed while fade is off), Hide pill when collapsed; **Terminal** (M27): Font, Size, Theme, Background, Cursor (with Blink), Copy on select; **General** (M27): Launch at login, Confirm before quitting, Intro ("Show Intro…", M29, §9.15); **Advanced** (kept last): Custom agents and other options. Controls:
  - **Agent:** a pop-up button (the profiles of the Agent menu, §9.5, with 16 pt logos; "(not installed)" ones disabled unless current); note "Changing it restarts the agent." → `switchAgent(to:)`.
  - **Working directory:** a pop-up button (the current folder, then recents, with folder icons, full path as tooltip; a separator; "Choose Folder…"); same note. A recent → `openDirectory(_, show: false)`; Choose Folder… → `pickFolder(show: false)` (§9.8), after which the page takes the keyboard back (`refocusSettings()`). The pop-up shows the current folder again at once; the change lands through `apply`.
  - **Hotkey:** `HotkeyField`, an inline shortcut field (§11.2), with its hint or error as the row description.
  - **Hotkey opens** (M25): a pop-up, Most recent pill / Most urgent first / Each pill in turn (§11), note "Which pill, when there are several." → `manager.setHotkeyTarget`.
  - **Pill size:** radio buttons in a row, Small / Medium / Large (§7.14).
  - **Usage meters:** a small `NSSwitch`; note "Limits left and reset times in the footer and around the pill."
  - **Agent status:** a small `NSSwitch` for `config.statusHooks` (§9.6); note that it applies the next time the agent starts (`TerminalSession.setStatusHooks(_:)` changes its config copy; `restart()` recomputes the spec).
  - **Auto-Open:** small switches "When the agent needs input", "When the agent is done", and "Take keyboard focus" (`autoOpenFocus`, description "With this off, the panel shows without taking your typing."), the third enabled only when one of the first two is on; then "Fold when you send a prompt" (`foldOnPrompt`, description "Back to the pill while the agent works.", §7.15). All four are disabled with Agent status off.
  - **Panel, Terminal, General** (M27; every option global, applied at once, §6.3, §7.20, §7.21, §9.1, §4): switches for the flags; **Faded opacity** and **Background** are `PercentSlider`s (a 100 pt small slider and its "50 %" label, 5 % steps) that apply while dragging and are saved (and the page refreshed) when the drag ends; **Font** a pop-up of "System Mono" then the installed fixed-pitch fonts (`availableFontNames(with: .fixedPitchFontMask)`) under family section headers, each face titled "Family Face" ("Regular" as the family alone), scanned once per launch; a saved font not in the list shows as System Mono. **Size** a label ("13 pt") and a stepper 9–24, description "⌘+ and ⌘– in the terminal, ⌘0 to reset."; **Theme** a pop-up Dark / Light / Follow system; **Cursor** a pop-up Block / Bar / Underline and a Blink checkbox, description "Agents can change it."; **Launch at login** a switch with the notes and button of §4. All go through one callback, `onChange(SettingsChange)` → `PillManager.applySetting`, which updates `config`, saves the key (`Config.saveValue`; `terminalFont` as JSON null for System Mono), applies it to every pill and session, and refreshes every settings page.
  - **Advanced:** "Custom agents and other options" (description "In config.json, read when Poppy starts.") with an "Edit config.json…" push button (`NSWorkspace.open`), for what stays file-only (custom `agents`).
  Every control accepts first mouse. The page accepts first responder and swallows every key except Tab / Shift-Tab (key view loop through all controls), so nothing reaches the terminal underneath; GlassPanel turns Esc and Return into Done (§6.2). `update(_ SettingsModel)` rebuilds the controls (the agent and folder lists each time).
  - `ExpandedView.setSettingsVisible(_:animated:)`: the view that ends up shown is unhidden first (so it can take the keyboard at once), then a 0.15 s crossfade; the other is hidden at the end unless a newer call came (generation counter). Unanimated sets the end state.
  - **Opening** (`openSettings()`, from "Settings…" in the menu or ⌘,; ignored while animating): collapsed → the page is shown instantly, `openingSettings = true`, `expand()` (the pill grows into the page); expanded → crossfade, `makeKeyAndOrderFront`, the page is first responder; already shown → refocus it. `focusTarget` is the page while it shows.
  - **Closing** (`closeSettings(animated:markSeen:)`): Done, Esc, Return, ⌘,; `collapse()` (instantly, not marking done seen: the next expand shows the terminal); `apply` with `show` (§9.9); a drop or paste into the agent (§9.10); an auto-open (§7.15) except while `openingSettings` (cleared in `finishAnimation()` after the pending auto-open retry). It refocuses the terminal, and marks done seen if the panel is key and `markSeen`.
  - **Kept** through Restart Agent and Agent ▸ / Working Directory ▸ changes without `show`.
  - **Changes:** M27's options → `applySetting` (above); pill size → `setPillDiameter`, Auto-Open → `setAutoOpen`, usage → `setShowUsage`, Agent status → `setStatusHooks` (each saved with `Config.saveValue`, §8.1). Each is followed by `refreshSettings()` (so a refused change shows the real value), as are `apply`, `switchAgent` and `HotKeyManager.onComboChanged` (every end of a recording). Closing the page cancels a recording in progress.
  - Logs `settings: shown` / `settings: closed`.
- **`UsageBar`** (M15, §9.7): a 22 pt footer along the bottom (full width, 12 pt side padding, autoresizing `[.width, .maxYMargin]`); `contentHost` then starts at 22 pt instead of 8 pt. `ExpandedView.setUsageVisible(_:)` shows or hides it and moves `contentHost`'s bottom edge (a terminal resize, so it's driven only by the harness and the Show Usage setting, never by fetch results). Contents, left to right, one group per window (short, then long): the window label (`5h`, `7d`, from the window's length), a 48×4 pt capsule meter filled to the **used** fraction (`labelColor` at 0.75 alpha, or `.systemRed` at ≥ 90 % used, over a `labelColor` 0.15 track), and text `"<left>% left · resets in <countdown>"` (11 pt, `secondaryLabelColor`, truncating tail). Countdown: `<1 h` → `"Xm"`, `<48 h` → `"Xh Ym"`, else `"Xd Yh"`; past or missing → no "resets" part. With no report yet it reads `"Usage: loading…"`; when unavailable, `"Usage unavailable"` (the reason in the tooltip). Each group's tooltip: `"<used>% of the <label> limit used, resets <local time>"`. Right-clicks show the context menu; clicks do nothing.

### 7.10 Poppy menu (context menu and menu bar)
`PanelController.makeMenu() -> NSMenu` is the single source of Poppy's menu, used by both the right-click context menu and the menu bar item (§7.12), so future settings appear in both places:
- It builds a new `NSMenu` with `autoenablesItems = false` and `delegate = self` (the controller, an `NSMenuDelegate`), and fills it via `populateMenu(_:)`, which removes all items and adds, in order (separators between the groups), each action item with explicit `target = self`:
  - While expanded only (M27): **"Collapse"** (`collapse()`; disabled while animating), then a separator. With keep-open (§6.3) a click outside may not fold the panel.
  - **"New Session"** (⌘T hint), **"New Pill"** (M25, `manager.newPillItem()`, §7.18), **"Rename Session…"**, **"Close Session"** (⌘W hint; M24 disabled it with one session; since M25 closing the last session removes the pill) (M24, §7.17). All disabled while animating.
  - separator
  - **"Agent ▸"** (M12): a submenu built by `makeAgentMenu()` (§9.5), for the selected session.
  - **"Working Directory ▸"** (M16): a submenu built by `makeDirectoryMenu()` (§9.8), for the selected session.
  - separator
  - **"Settings…"** (M22; ⌘, shown as a hint, handled by GlassPanel, §6.2): `openSettings()` (§7.9). Disabled while animating. Then, in a downloaded Poppy only, **"Check for Updates…"** ("Update Available…" while a scheduled check's update waits; §12.4). Pill Size, Auto-Open, Show Usage and Set Hotkey (M10–M15) moved from the menu to the settings page in M22.
  - separator
  - **"Restart Agent":** action `restartAgent` restarts the selected session.
  - separator
  - **"Quit Poppy":** action `quit` calls `NSApp.terminate(nil)`.
- `menuNeedsUpdate(_:)` calls `populateMenu(_:)` again, so the long-lived menu bar copy is rebuilt each time it opens and never shows stale state.
- `PanelController.showContextMenu(event:in:)` makes its pill the most recent (§7.18), then shows `makeMenu()` with `NSMenu.popUpContextMenu(menu, with: event, for: view)`. The menu acts on the pill it was opened from.
- `populateMenu(_:clear:)`: `clear: false` appends, for the menu bar menu (§7.12).

### 7.11 Pill contents (the harness logo, M11)
- `pillTitle` = `lastPathComponent` of the first whitespace-separated word of `config.command` (for example, `/usr/local/bin/claude --x` becomes `claude`). From M11 it is used only by the expanded header's title (§7.9).
- **`Harness`** (`Views/HarnessLogo.swift`, `nonisolated enum`): `.claude`, `.codex`, `.antigravity` (M19, command word `agy`, §9.11), `.opencode`, `.shell` (command word `sh`, `bash`, `zsh`, `fish`, `dash`, `ksh`, `tcsh`, `csh` or `nu`: a plain terminal, §7.17; displayName "Terminal", logo SF Symbol `terminal` at 0.75 × the points, no status hooks or usage), `.other` (`.gemini` existed until Gemini CLI support was removed after M19), from the command's first word after any leading `NAME=value` words (M14), lowercased (`claude`, `codex`, `gemini`, `opencode`; anything else, including aliases and wrappers like `npx …`, is `.other`). `displayName`: "Claude Code", "Codex", "Gemini CLI", "opencode", "Poppy". Computed from `config.command` at launch, and again by `switchAgent` (§9.5) when the agent changes.
- **The pill** shows no text, only a centered `NSImageView`, 24×24 pt on the default pill (scaled with the pill size, §7.14), `imageScaling = .scaleProportionallyUpOrDown`, `contentTintColor = .labelColor`, showing `HarnessLogo.image(for: harness, points: 24)`. `PillView.init(frame:harness:title:)` calls `update(harness:title:)` (also called on an agent switch, §9.5), which sets the logo, and the tooltip and accessibility label to `displayName`, or `pillTitle` when the harness is `.other` (so `zsh` or `aider` is named, not "Poppy"). It's an accessibility element with role `.button`; `accessibilityPerformPress()` calls `controller.expand()` unless animating.
- **Several sessions** (M24, §7.17): the logo is the selected session's agent; the tint is the **most urgent** status across the pill's sessions (waiting > working > done, which is always unseen since seen done is idle > idle). `setStatus(_:sessionName:selected:needYou:)`: with 2+ sessions the label becomes `"<agent> — <selected name> (<selected status>), N sessions need you"` (the count only if > 0). With one session the arguments are nil/0 and everything is exactly as before.
- **Badge** (M24): `CountBadge`, the number of sessions that need you (waiting, or done and unseen), shown only with 2+ sessions and a count > 0. An opaque capsule at the top center, 2.5 pt below the pill's top edge (mirroring the DEV tag at the bottom), height `round(diameter × 0.22)` (8 / 10 / 12 pt), the number in heavy system font at 0.78 × the height, at least as wide as high. Fill `labelColor` at full alpha (black in light mode, white in dark; resolved in `updateLayer`, since `labelColor` is translucent in dark mode), text `textBackgroundColor`, so it never reads as a status color. It stays inside the circle (the glass clips its content; the fallback masks it), covering only where the ring starts, not its extent. Chosen from offscreen renders of three placements at all three sizes with the DEV tag and ring. Takes no clicks; not an accessibility element (the label carries the count). `PillView` keeps the preset `diameter` itself, since its bounds are the panel's while expanded.
- **Logos are black-and-white only** (the user's choice in M11: no brand colors). Each is a transparent PNG, black on alpha, used as a template image, so it tints to `labelColor` on the pill (black in light mode, white in dark) and follows the menu bar's appearance.
- **`HarnessLogo.image(for:points:)`** loads `<name>.png` (`claude`, `codex`, `antigravity`, `opencode`; `.other`, i.e. unrecognized CLIs, uses `poppy`; `.shell` uses the symbol), sets `size` to `points`×`points`, `isTemplate = true`, `accessibilityDescription = displayName`. `HarnessLogo.menuBar(points:)` loads `poppy-menubar.png` the same way (description "Poppy"; M16, replacing `poppy(points:)`). A file that can't be found logs `logo: <name>.png not found in [...]` and falls back to SF Symbol `terminal` (natural size, template).
- **Where the PNGs are loaded from**, first match wins:
  1. `Bundle.main.resourceURL/Logos` (the .app's `Contents/Resources/Logos`, §12);
  2. Debug builds only (`#if DEBUG`): `<repo>/Resources/Logos`, found from `#filePath`, for `swift run` from this checkout. Release builds don't embed the checkout path, and a bundled app missing its Logos folder logs the problem.

  SwiftPM resources (`Bundle.module`) are not used: in a .app they'd need a bundle beside `Contents/`, which breaks code signing.
- **Files:** `Resources/Logos/<name>.png`, 128×128 px RGBA, rendered by `scripts/render-logos.swift` (paths found from `#filePath`, so it runs from anywhere; fails if no SVGs are found) from `Resources/Logos/src/<name>.svg`. The PNGs are committed and `bundle.sh` doesn't re-render them: re-run the script after editing any SVG. The script draws each SVG, then fills black with `.sourceIn` so every covered pixel is pure black at its original alpha.
- **Poppy's own logo** (`src/poppy.svg`, added by the user in M11): a four-petal flower with a stem and leaf, black on transparent, 24×24 viewBox, designed to stay legible at 18 px. Its arcs already have separated flags. It stays the pill's logo for unrecognized CLIs.
- **The menu bar mark** (`src/poppy-menubar.svg`, added by the user in M16): the same flower with round petals (four circles and a center circle, all separate), stem and leaf; circles and plain paths only. Used only for the menu bar icon (§7.12).
- **The app icon** (`Resources/AppIcon.icon`, an Icon Composer file; `CFBundleIconFile` and `CFBundleIconName` `AppIcon`): what Finder, Spotlight, the DMG and Sparkle's dialogs show (Poppy has no Dock icon). Icon Composer's automatic fill (a light gray tile) with one layer, `Assets/poppy.svg` (`poppy.svg` at 640×640 pt, since Icon Composer draws an SVG at its own size on its 1024 pt canvas), automatic fill (a dark flower) with Liquid Glass: the user's choice over a red-orange tile with a white flower. Edit it in Icon Composer (Xcode → Open Developer Tool), then run `scripts/compile-app-icon.sh`: `actool` compiles it to `Resources/Assets.car` (the Liquid Glass icon, with its dark, tinted and clear variants, on macOS 26) and `Resources/AppIcon.icns` (macOS 14–15). Both are committed, so building Poppy needs only the Command Line Tools, not Xcode. `bundle.sh` and `release.sh` copy both into `Contents/Resources/`.
- **Sources:** the harness SVGs are the mono marks from lobehub/lobe-icons (`@lobehub/icons-static-svg`, MIT License, Copyright (c) 2023 LobeHub; the same marks platoon vendors). The full license, with a note that the marks remain their owners' trademarks, is `Resources/Logos/src/LICENSE-lobe-icons`, and `bundle.sh` ships it next to the PNGs. CoreSVG can't parse SVG arcs with packed flags (`a14 14 0 01-4 3`, "wrong number of floats"; verified in a scratchpad test), so their path data was normalized to separate the flags (`0 1`). Normalize any new or updated logo the same way before rendering.

- **Usage ring** (M15, §9.7): a `CAShapeLayer` circle just inside the glass edge (inset `lineWidth / 2 + 1.5` pt; `lineWidth` 2.5 pt on the 44 pt pill, scaled with the diameter), starting at 12 o'clock and running clockwise, `strokeEnd` = the **short window's** used fraction, round caps, with **no track** (nothing drawn for the unused part, so it sits directly on the glass) and **no color**: always `labelColor` at 0.75 alpha, never red (the user's choice in M15; the footer meter keeps its red warning). Its CGColor is resolved in `viewDidChangeEffectiveAppearance` inside `performAsCurrentDrawingAppearance` from `labelColor.cgColor.copy(alpha:)`; a stored `withAlphaComponent` color kept the appearance it was first resolved in (the ring stayed white in light mode). The footer's colors are computed on each draw for the same reason. Hidden when there's no current report for the running harness. The tooltip and accessibility label get `" · <used>% of 5h used"` appended (after the status suffix). The logo tint (status) is unaffected.

### 7.12 Menu bar item (M8; icon M11)
- `AppDelegate` creates it after the controller: `NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)`.
- `button.image` = `HarnessLogo.menuBar(points: 18)` (M11; the round-petal mark since M16; §7.11): Poppy's own logo, whatever the harness, so the menu bar item is always recognizably Poppy. It's a template, so it adapts to light and dark menu bars. `button.toolTip = "Poppy"`. It shows agent status only with Hide pill on (M27, §7.21); otherwise only the pill does (§7.15).
- If the image has zero size, `button.title = "P"` and a log line, so the item is never invisible.
- `statusItem.menu = manager.statusMenu` (M25; `controller.makeMenu()` before), delegate the manager, repopulated on each open (`populateStatusMenu`). Clicking the icon shows the menu; no custom click handling. Contents:
  - With Hide pill on and the most recent pill hidden (M27, §7.21): **"Show"** (opens it, `open()`), then a separator.
  - With 2+ pills: a "Pills" section header, then one item per pill in creation order (`menuTitle`: the selected session's name, the pill's most urgent status suffix, and " · N sessions" with 2+; `menuImage`: the selected agent's 16 pt logo; checked for the most recent pill); picking one calls `open()` on it. Then a separator.
  - Then the most recent pill's own menu (§7.10), acting on that pill.
  - With no pill: New Pill, New Session (both make a new pill), Quit.
- `appLog("status item created")`.
- The accessory policy is unchanged: no Dock icon, and opening the menu does not activate Poppy.

### 7.13 Resizing the expanded panel (M13)
- While expanded the panel is titled (§5). In expand's frame-animation completion, once fully grown (not earlier, so an edge drag can't fight the grow animation), `PanelController` calls `panel.setResizable(true)` and sets `panel.contentMinSize = ExpandedView.minSize` (480 × 300; it limits user resizes only, code-driven frames ignore it). `GlassPanel.setResizable(_:)` inserts or removes `.resizable`. At the start of collapse `PanelController` calls `panel.setResizable(false)` (and `setTitledChrome(false)` also removes `.resizable`). So the system provides edge and corner resizing, cursors included. `isMovable` stays false; moving is still the header drag.
- `GlassPanel.zoom(_:)` is overridden to do nothing, so double-clicking the hidden titlebar area under the header can't resize the panel.
- `PanelController.expandedSize` is the size the user chose; loaded from `state.json` (each dimension at least the minimum), else `ExpandedView.defaultSize`.
- **At expand**, before animating: fit it to the screen, each dimension `max(min(expandedSize, visibleFrame inset by 8), minSize)`, and if that differs from the ExpandedView's current size, `setFrameSize` it (it's hidden, so the terminal's one resize is invisible). `expandedSize` itself isn't changed. `expandedFrame(fromPill:)` and `pinExpandedView` use the ExpandedView's current size.
- **Live resize** (`NSWindow.willStartLiveResizeNotification` / `didResizeNotification` / `didEndLiveResizeNotification` for the panel, selector observers, expanded only). The terminal reflows **while dragging** (the user asked for this in M13), coalesced so the agent isn't sent a resize on every mouse move:
  - All three handlers do nothing unless expanded and not animating.
  - Start: `expandedView.autoresizingMask = [.maxXMargin, .minYMargin]` (pinned top-left, so the header stays at the top).
  - Each `didResize` while `panel.inLiveResize`: if no update is pending, schedule one `liveResizeInterval` (0.05 s) later (`liveResizeUpdatePending`), which, if still expanded and in live resize, sets `expandedView.frame` to the container bounds. So the ExpandedView (header, `contentHost` via autoresizing `[.width, .minYMargin]` / `[.width, .height]`, and the terminal view) follows the window at most ~20 times a second; between updates growing shows a sliver of bare glass and shrinking clips.
  - End (`applyUserResize()`): clamp the panel frame (§7.4) and apply it if it moved; `expandedSize` = the container size; `expandedView.setFrameSize(expandedSize)` (the final size); `pinExpandedView`; `refreshShadow()`; `pillFrame` from the new frame (§7.6); save state; log `expanded size WxH`.
- A `didResize` while expanded, not animating and **not** in live resize (e.g. a macOS window-tiling command) runs `applyUserResize()` at once if the ExpandedView's size differs from the container's.
- `collapse()` does nothing while `panel.inLiveResize`.

### 7.14 Pill size presets (M13)
- `PanelController.pillPresets`: Small 36, Medium 44 (default), Large 56 pt. `pillDiameter` is global (M25: `PillManager.pillDiameter`, every pill the same size), loaded from `state.json` if it's one of these, else 44. `pillSize` and `pillCornerRadius` (diameter / 2) are computed from it.
- **Logo size:** `PillView.logoSize(forDiameter:)` = `round(diameter × 24 / 44)` (20, 24, 31); `PillView.setDiameter(_:)` updates the logo's width and height constraints. The logo image itself is always requested at 24 pt and scaled by the image view.
- **Settings page:** "Pill size" (§7.9) shows the presets as radio buttons; a choice calls `setPillDiameter(_:)`, i.e. `manager.setPillDiameter`, which calls every pill's `pillDiameterChanged()` and saves the layout once:
  - Ignored if unchanged or any pill is animating. Each pill sets the logo size.
  - Collapsed: the new frame keeps the corner nearest the screen corner (`anchor(for: pillFrame)`, §7.5), is clamped, and applied; `glass.cornerRadius = pillCornerRadius`; `refreshShadow()`; `pillFrame` = it.
  - Expanded: nothing moves; the next collapse uses the new size (`pillFrame(fromExpanded:)` and the collapse completion's corner radius).

### 7.15 Auto-open (M14)
Driven by status changes (§9.6), in `PanelController.statusChanged(_:_:)` (the session and its new status, M24), which also calls `sessionsChanged()` (pill tint, badge, rows; `PillView.setStatus` (logo tint, plus " (working)" / " (needs input)" / " (done)" in the tooltip and accessibility label, so status isn't conveyed by color alone). Only the pill shows status: the menu bar icon never changes color (the user's choice in M14).
- **Several sessions** (M24): each rule below is about the session that reported (the *opener*). `autoOpenedFor` is paired with `autoOpenedSession` and `pendingAutoOpen` with `pendingAutoOpenSession` (session ids). The user is **busy** when the panel is expanded and key on another session, or while the close question shows: then the auto-open is skipped (logged `auto-open: skipped (busy in another session)`), and only the row tint, pill color and badge change. Otherwise the opener is selected first (logged `…, selecting <name>`), then the usual open: collapsed → expand on it; expanded but not key → focus (or not) as below, now on it. `done` is marked seen only if the opener is the selected session and the panel is key. A turn ending (`done`) refreshes usage for the opener's agent (§9.7).
- **Several pills** (M25): the user is also busy when **another pill's** panel is expanded and key (logged `auto-open: skipped (busy in another pill)`). Otherwise the usual open: a collapsed pill expands, which folds any other open (not key) pill (§7.18). The wait for animations checks every pill (`manager.isAnimating`), and every pill's pending auto-open is retried when any pill finishes animating (`manager.animationFinished()`, from `finishAnimation()`).
- **Arming:** a `.waiting` auto-open collapses only on the **first** status after it, from the opener, and only if that is `working` (the user answered) and the opener is still the selected session. Any other status (e.g. a denied prompt ending the turn with `done`) clears `autoOpenedFor`, so a later prompt never collapses the panel. Any status other than the pending one also clears `pendingAutoOpen`.
- **working:** if that first status after a waiting open, expanded and not animating, `collapse()`: focus goes back to the app underneath (like claude-popup's detach hook). Not after a `.done` auto-open, where the user is typing the next prompt in the panel, and not while the panel is pinned (M27, §6.3; pinning means "leave it open"). It still happens with folding off.
- **Fold when you send a prompt** (`config.foldOnPrompt`, default false; the user asked for it): otherwise, on `working` from the selected session while the panel is expanded, key, not animating, not pinned and not under the settings page, `collapse()` (logged `auto-open: folding, the agent is working`), so focus goes back to the app underneath. A status only changes once per turn (`idle`/`done` → `working`), so it folds right after Return on a prompt, or after answering a permission prompt in the panel; tool calls during the turn don't re-fold an opened panel. Background sessions and a panel you've left (not key) never fold.
- **waiting:** if `config.autoOpenOnInput`, `autoOpen(for: .waiting)`.
- **done:** if expanded and key, `markDoneSeen()`; else if `config.autoOpenOnDone`, `autoOpen(for: .done)`.
- **Settings page** (§7.9): an auto-open while it shows closes it (logged `closed settings`) and refocuses the terminal, unless the expand that opened it from the pill is still running. Done isn't marked seen while it shows (`statusChanged` and `panelDidBecomeKey` skip it); closing it marks it.
- **`autoOpen(for:)`**: while animating, in live resize, or with a mouse button down (`NSEvent.pressedMouseButtons != 0`; a pill drag would keep moving the now-expanded window and save its frame as the pill's), it logs `waiting`, stores `pendingAutoOpen = reason` and returns; `retryPendingAutoOpen()` runs it again from `finishAnimation()`, the end of a live resize, or (mouse down) a 0.25 s re-check, if the session's status still equals the reason. While the hotkey is being recorded (`hotKeys.isRecording`, §11.2; closing the page would cancel it) it's skipped (logged), not retried.
  - Collapsed: `expand(focus: config.autoOpenFocus)`, then `autoOpenedFor = reason`. In expand's frame completion, right after `makeKeyAndOrderFront`, if `autoOpenedFor != nil`, `panel.ignoreKeys(for: 0.4)`, so the guard starts when the panel actually takes the keyboard. In expand's fade completion, if `autoOpenedFor == .waiting` and the status has already moved on: clear it, and `collapse()` if it's `working` (the user answered during the animation).
  - Expanded but not key: with `autoOpenFocus`, `ignoreKeys(for: 0.4)`, `makeKeyAndOrderFront`, first responder = `focusTarget`; without it, only `orderFrontRegardless()`. `autoOpenedFor` is unchanged.
  - Expanded and key: nothing.
- **`autoOpenedFor`** is cleared at the start of every `expand()` and `collapse()`, so manual opens never auto-collapse.
- **Key guard:** `GlassPanel.ignoreKeys(for:)` sets `ignoreKeysUntil` and `dropRepeats`. While `ignoreKeysUntil` is in the future, `sendEvent` drops `keyDown` events and `performKeyEquivalent` returns true (so ⌘ shortcuts such as ⌘V are swallowed too). After it, `keyDown` auto-repeats (`isARepeat`) are still dropped until a fresh key press or any key-up (a Return held from the previous app would otherwise repeat into the prompt and confirm it). It protects against typing meant for the previous app landing in the agent, e.g. answering a permission prompt with a stray keystroke or paste.
- **"Focus the Panel" off** (`config.autoOpenFocus = false`; the user asked for this in M14): `expand(focus: false)` sets the first responder but calls `orderFrontRegardless()` instead of `makeKeyAndOrderFront`, so the panel appears while typing keeps going to the user's app (no key guard needed). Clicking into the panel, or the hotkey (§11, "expanded and not key"), focuses it.
  - The click-outside monitor (§6.3) is installed in expand's fade completion only if the panel is key; otherwise when it first becomes key (`panelDidBecomeKey`, if expanded and not animating; installing is idempotent). Without this, the user's next click in their own app would collapse the unfocused panel at once. So an unfocused auto-open stays until the user clicks in and then out, presses the hotkey, or (after a `.waiting` open) the agent is working again.
- **"Done" seen:** `NSWindow.didBecomeKeyNotification` for the panel calls `markDoneSeen()` on the selected session (M24; also on selecting a session while key) (and installs the click-outside monitor if expanded and not animating), however it became key (expand, the hotkey, an auto-open, a click into it).
- **Logging** (added while debugging the first M14 test, where the option simply wasn't on): `auto-open: <key> = <bool>` on a toggle (and `not saved; it applies until Poppy quits` if saving fails); `auto-open: off for input` / `off for done` when a status arrives with the option off; `auto-open: expanding` / `focusing` / `already focused`, or `skipped (…)`.

### 7.16 Reappearing after a Space swipe (M18)
**Problem.** When the user switches Spaces with a 3-finger trackpad swipe (e.g. fullscreen Chrome → desktop), the WindowServer hides the panel for the whole swipe and then shows it again, with no animation either way. The user asked for a Liquid Glass animation. Only the **reappearance** is animated: the panel is already invisible when Poppy learns of the swipe, and stays invisible for all of it, so a disappear or track-the-finger animation could never be seen.

**Signal (measured with a scratchpad probe on macOS 26, 2026-09-30).** `NSWindow.didChangeOcclusionStateNotification` for the panel, reading `panel.occlusionState.contains(.visible)`:
- It turns *not visible* when the swipe starts and *visible* when the panel is shown again: 1.4 s apart for a slow swipe, tens of ms for a fast one. A swipe that snaps back (no Space change) gives the same pair.
- `NSWorkspace.activeSpaceDidChangeNotification` arrives at the same moment as *visible* or up to ~330 ms after it, and never for a snapped-back swipe, so it is not the trigger.
- During the swipe the panel stays `isVisible == true` (it stays in the on-screen window list).
- A real `orderOut` gives *not visible* with `panel.isVisible == false`. Collapse's same-turn `orderOut` + `orderFrontRegardless` (§6.1) gives no notification at all, nor do the expand/collapse style-mask changes with the animated frame change (re-measured twice after the goldfish code review asked). Setting `panel.alphaValue` gives no notification.
- **A window at `alphaValue` 0 counts as not visible**: ordered in again at alpha 0, it stayed *not visible* (no notification, polled `false`). So the window alpha must not be used to hide the panel while waiting, or *visible* would never come. At `alphaValue` 0.01, or at alpha 1 with the content view's layer at opacity 0 (and `hasShadow = false`), it turned *visible* ≈ 15 ms after `orderFrontRegardless` (measured on a borderless panel like the pill; the titled expanded panel is covered by Verification). Poppy uses the content layer: the window alpha is never touched.
- *Not visible* periods with no Space change were also seen (cause not identified; possibly Mission Control or aborted swipes). Screen lock, display sleep, and any window that covers the panel completely (e.g. a notification banner over a pill in the top-right corner) give it too. All of them are treated the same and this is accepted: the panel animates in when it's shown again.
- The content view's layer has `anchorPoint` (0, 0) and is not geometry-flipped (measured); the pivot is still computed, not assumed.
- Rejected: the private DockControl/gesture CGEvents (types 29/30). A listen-only session tap received nothing without Input Monitoring/Accessibility, which Poppy doesn't need today, and it would not help anyway since the panel isn't drawn during the swipe.

**State (in `PanelController`).**
- `private var awaitingReveal = false`.
- `private var revealWatchdog: Timer?`, `private var revealWatchdogTicks = 0`, `static let revealWatchdogMaxTicks = 20`.
- `private var revealGeneration = 0`, incremented at the start of both `armReveal()` and `reveal()`; a reveal's completion only acts if the generation is still its own (a spring cut off by a re-arm may complete late, after the next `reveal()` has started).
- Constants: `static let revealScale: CGFloat = 0.86`, `static let revealFadeDuration: TimeInterval = 0.18`, `static let revealWatchdogInterval: TimeInterval = 0.5`. Spring: `mass 1, stiffness 320, damping 36` (damping ratio ≈ 1.0, critically damped: it never grows past full size, because the glass is the window's content view and anything past the window bounds would be clipped).

**`GlassBackgroundView`** (new in M18): `wantsLayer = true` in `init`, right after `super.init(frame:)`, so `glass.layer` always exists.

**Observer.** Selector-based, added in `init` with the others (§5): `NotificationCenter.default`, `NSWindow.didChangeOcclusionStateNotification`, `object: panel`, `@objc private func panelOcclusionDidChange(_ notification: Notification)` in `// MARK: - Observers`. It reads the *current* `panel.occlusionState`:
- **Not visible**, `panel.isVisible`, and `!awaitingReveal` → `armReveal()`.
- **Not visible** with `panel.isVisible == false`: ignored (Poppy never orders the panel out for longer than one turn; this is only a guard).
- **Visible** and `awaitingReveal` → `reveal()`.
- Anything else: ignored. So if both notifications of a very fast swipe are handled only after the panel is visible again, nothing animates (and nothing is left transparent). Fast swipes may therefore not animate; that is expected.

**`private func armReveal()`:**
1. `awaitingReveal = true`; `revealGeneration += 1`.
2. `glass.layer?.removeAnimation(forKey: "reveal")` and `glass.layer?.removeAnimation(forKey: "revealFade")` (a reveal still running is cut off).
3. `panel.hasShadow = false`. The window shadow draws the glass rim (§5) and can't scale with the glass, so it is off until the scale ends.
4. `glass.alphaValue = 0` (the `GlassBackgroundView`, i.e. its layer's opacity; **not** `panel.alphaValue`, see Signal). Nothing else sets `glass.alphaValue`.
5. Start the watchdog: `let timer = Timer(timeInterval: revealWatchdogInterval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { … } }`, `timer.tolerance = 0.1`, `RunLoop.main.add(timer, forMode: .common)` (so it also ticks while a Poppy menu is tracking), `revealWatchdog = timer`. The block calls `revealWatchdogTick()`: `revealWatchdogTicks += 1` (reset to 0 when arming); if the panel is visible, `reveal()` if still armed; else after `revealWatchdogMaxTicks` (10 s, e.g. screen lock or display sleep) it invalidates itself and leaves the reveal to the notification, a Space change or a user action. This covers a missed or coalesced *visible* notification when no Space change follows (a snapped-back swipe). It is invalidated in `reveal()`.
6. `appLog("reveal: armed")`.
The panel is already hidden by the system, so nothing visible changes. The point is that the first frame the WindowServer shows afterwards is transparent, not the old content at full opacity.

**`private func revealIfArmed()`**: `if awaitingReveal { reveal(scale: false) }`. Called first thing (before their guards) in `expand()`, `collapse()` and `hotkeyPressed()`, so a user action never works on a transparent panel even if every other path failed. It plays `reveal(scale: false)`, a fade only: the window is about to change size, which would throw the scale's pivot off center. Not in `autoOpen(for:)` (goldfish review): a status change during a swipe or while the screen is locked would reveal while still hidden and lose the animation; an auto-open that expands goes through `expand()` anyway, and one that only focuses an expanded panel leaves the reveal to the notification/watchdog.

`activeSpaceDidChange` (§5) keeps calling `orderFrontRegardless()`, and then also calls `reveal()` if `awaitingReveal && panel.occlusionState.contains(.visible)`.

**`private func reveal(scale: Bool = true)`** (callers check `awaitingReveal` first):
1. `awaitingReveal = false`; `revealGeneration += 1`; `let generation = revealGeneration`; `revealWatchdog?.invalidate()`; `revealWatchdog = nil`.
2. `let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`.
3. `CATransaction.begin()`; `CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { … } }`. The block: `guard let self, generation == revealGeneration, !awaitingReveal else { return }`, then `panel.hasShadow = true` and `panel.refreshShadow()`. The completion waits for the Core Animation animations added in this transaction (the fade, and the spring unless Reduce Motion), so the shadow comes back when both have finished. Backup that doesn't depend on Core Animation (in case a style-mask change or `orderOut` in the same turn, e.g. via `revealIfArmed()` in `expand()`/`collapse()`, drops the animations without completing them): after the commit, `DispatchQueue.main.asyncAfter(deadline: .now() + max(revealFadeDuration, springDuration) + 0.05)` (with `springDuration = 0` under Reduce Motion) runs the same guard and restores the shadow the same way if `!panel.hasShadow`.
4. Fade: `glass.alphaValue = 1` (the model value, set inside the transaction; not through `animator()`), then add an explicit `CABasicAnimation(keyPath: "opacity")` to `glass.layer`: `fromValue = 0`, `toValue = 1`, `duration = revealFadeDuration`, `timingFunction = CAMediaTimingFunction(name: .easeOut)`, key `"revealFade"`. (Setting the model value on a layer-backed view's `alphaValue` outside an animator group does not animate implicitly, so the explicit animation is the only one.)
5. If `scale && !reduceMotion`, add the scale spring to `glass.layer` (the `GlassBackgroundView` that is `panel.contentView`; its sublayers, i.e. the glass, `PillView` and `ExpandedView`, scale with it):
   - `let spring = CASpringAnimation(keyPath: "transform")`; `mass = 1`, `stiffness = 320`, `damping = 36`, `initialVelocity = 0`, then `spring.duration = spring.settlingDuration` (read after the other properties are set).
   - `fromValue = NSValue(caTransform3D: from)`, `toValue = NSValue(caTransform3D: CATransform3DIdentity)`, where `from` is a scale of `revealScale` about the center of the layer. From the layer itself (`layer.bounds.size` = `(w, h)`, `layer.anchorPoint` = `(ax, ay)`): `dx = w·(0.5−ax)`, `dy = h·(0.5−ay)`, `from = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(−dx, −dy, 0), CATransform3DMakeScale(s, s, 1)), CATransform3DMakeTranslation(dx, dy, 0))` (`CATransform3DConcat(a, b)` applies `a` first).
   - Not additive (`isAdditive` stays false). The model `transform` is never set, so it stays identity and AppKit's own layout of the layer is untouched.
   - `layer.add(spring, forKey: "reveal")`.
6. `CATransaction.commit()`.
7. **Rim follows the glass** (after the user's M18 test: with the shadow off until the spring settled, the rim visibly popped in at the end). If scaling: `panel.hasShadow = true` right away, and a `CADisplayLink` from `glass.displayLink(target:selector:)` (`.common` mode, stored in `revealShadowLink`) calls `panel.invalidateShadow()` every frame until `CACurrentMediaTime() + springDuration`, then stops and calls `refreshShadow()`. The shadow is traced from the window's current content, so the rim fades and scales with the glass. `armReveal()` stops a running link. The CATransaction completion and the backup then find `hasShadow` already true and do nothing. The fade-only paths keep the shadow off until the fade ends (0.18 s).
8. `appLog("reveal: play")`, or `"reveal: play (reduce motion)"` / `"reveal: play (fade only)"` (from `revealIfArmed()`) without the scale.

**Interaction with the rest.**
- Independent of `state` and `isAnimating`: it touches only `glass.alphaValue`, `hasShadow` and two layer animations on `glass`, none of which expand/collapse (frame and `PillView`/`ExpandedView` alpha, §7.7) touch; the window alpha is never changed, and it never changes key status, frames or the first responder. The panel stays interactive during the reveal; hit-testing ignores the layer transform, so a click in the first ≈ 0.3 s lands on the unscaled position (accepted). If an expand/collapse or a resize (§7.13) starts during the spring, the pivot is based on the old bounds; the slight off-center scale is accepted.
- Other code calls `refreshShadow()` (e.g. `becomeKey`, animation completions) while `hasShadow` is false: harmless; the completion in step 3 recomputes it once `hasShadow` is back.
- No config flag or menu item.

**Verification (the user, by eye):** swipe slowly and fast between a fullscreen app and the desktop, and snap a swipe back, with the pill collapsed and with the panel expanded (key and not key): each time the panel reappears with the fade and scale (a fast swipe may reappear without it), never flashes at full opacity first, never stays invisible, and the glass renders correctly while scaling (if not: fade-only, i.e. drop step 4). Swipe again right after the panel reappears (re-arm mid-reveal). Press the hotkey mid-swipe: the panel expands and its rim comes back. Expanded and not key: it reappears with no user action (must pass). The glass looks right while fading, too (fallback: no fade; `glass.alphaValue = 1` without animation at the start of the reveal, scale only). Expanded and key: the window outline has no square hairline or other glitch while `hasShadow` is off (fallback: keep the shadow on while expanded, or fade only). Expand/collapse, the hotkey and drags must look and behave exactly as before (no `reveal:` log lines from them). With Reduce Motion on, it only fades.

### 7.17 Sessions and the sidebar (M24)
One pill holds one or more **sessions**: each an agent with its own terminal view, command, working directory, status and name. Several pills are §7.18 (M25); dragging sessions between them is §7.19 (M26). A pill with one session looks and behaves as before M24, apart from the new menu items and shortcuts.

**`TerminalSession`** (§9.1) gains `id: UUID`, `customName: String?`, `defaultName` and `name` (`customName ?? defaultName`), `command`, `workingDirectory` (the launch spec's directory, normalized, §9.8), `attach(to:)` / `detach()` and `isShown`. `attach` starts the agent the first time; after that it puts the existing view back into the host, sized to `host.bounds` (one SIGWINCH if the size changed meanwhile). `detach` removes the view from its host, and the agent keeps running with its output still going into the view's buffer. A restart while detached creates the new view without adding it (`attached` is false). The status callbacks capture the session weakly, so they're rewired per session (`makeSession`).

**`PanelController`** holds `sessions` (in sidebar order, never empty) and `selectedIndex`; `session` is the selected one. Only the selected session's view is in `contentHost`.
- **Names:** the default is `directoryName` of the folder; if another session already has that name, the lowest free `"<name> 2"`, `"<name> 3"`, and so on (`uniqueName`). A default name follows a folder change; a custom one is kept. Renaming to an empty or blank name goes back to the default (renumbered). Names are trimmed.
- **New session** (`newSession(command:directory:)`): the header's ＋ (§7.9), ⌘T, New Session, or the ⌄ menu. By default it uses the selected session's command and folder. It's appended, the sidebar is updated first (so the new agent starts at its final width), selected (which starts its agent), and shown: settings closed, then collapsed → expand, expanded → key and focus. During an animation it's added and selected, and the running expand shows it. Logs `session: new "<name>" (N sessions)`.
- **The ⌄ menu** beside the header's ＋: a section header "New Session in <folder>", one item per agent profile (§9.5, logo, "(not installed)" disabled), each a new session in the selected one's folder, (leaving out `.shell` commands, e.g. a selected terminal session's, §7.11), then **Terminal** (SF Symbol `terminal`; the user asked for it): a new session running a plain shell, `ShellEnvironment.terminalCommand` (`<login shell> -l`, run inside the usual `-l -i -c` shell, §9.2), then "New Session in Folder…" (the folder picker, §9.8; the folder goes into the recents).
- **Select** (`select(_:)`, a row click, ⌘1–9, an auto-open): cancels a close question, detaches the old view, attaches the new one, then `selectionChanged()`: the pill logo and label, the header path, `usage.setCommand` / `setAgentModel` (§9.7), the settings page if it shows, and `sessionsChanged()`. It scrolls the row into view, gives the terminal the first responder if expanded (not under the settings page or a question), and marks done seen if the panel is key. A row click also closes the settings page. Logs `session: selected "<name>"`.
- **Change agent or folder** (Agent ▸, Working Directory ▸, the settings page, `apply`): the selected session only, through `changeAgent` (§9.5, §9.8). `config.command` and `cwd` are still saved: they're the defaults for new sessions and the next launch.
- **`sessionsChanged()`**, after any status, selection, name or count change: the pill (§7.11), the header title, the sidebar width (0 with one session) and its rows.
- **Close** (`closeSession(_:)`: a row's ×, ⌘W, Close Session, a row's menu): any session (M24 kept the last one; since M25 closing a pill's last session removes the pill, `manager.remove`, §7.18). An idle or done session closes at once. A working or waiting one asks first (below). `removeSession` clears its callbacks, runs `terminateChild(reap: true)` (§9.4) and detaches it. If it was selected, the next one is selected, or the previous one if it was last. Logs `session: closed "<name>"`.
- **An agent that exits on its own** keeps its row, with "process exited… Press Enter to restart." in its terminal (§9.3).
- **Rename** (`beginRename`): a double-click on a row, Rename… in a row's menu, or Rename Session… in the Poppy menu (from the collapsed pill, after the expand, via `afterExpand`). With the sidebar showing names it's edited in the row, otherwise (one session, or the rail) in the header title. `RenameField`: Return commits, Esc cancels, clicking elsewhere commits. Then the terminal gets the keyboard back. Logs `session: renamed to "<name>"`.
- **Quit** ends every session's agent (§4).

**The close question** (`ExpandedView.showConfirm`, `ConfirmView`): for a session that's working or waiting. Like a sheet on that session:
- **Where:** a background row's × first selects that session. The question covers everything right of the sidebar and below the header (the terminal, its margins and the footer strip). The header and sidebar stay unchanged and usable.
- **Look:** a still image of the terminal (`cacheDisplay`, taken just before) in place, with the terminal's 10 pt corners, at 15 % opacity, so the area reads as the same bare glass as the sidebar and header. Centered on the terminal's area: the session's agent logo (40 pt, tinted by its status), a bold title "Close "<name>"?", a secondary message ("Its agent is still working." / "…is waiting for your answer." plus "Closing the session ends it."), and two equal-width large push buttons, Cancel (Esc) and Close (Return, the default, `hasDestructiveAction`). It uses the system's light or dark colors.
- **Why the live terminal is detached meanwhile:** SwiftTerm follows the mouse for the whole window (a window-level `mouseMoved` monitor) and sets the I-beam cursor regardless of what covers it, so an overlay alone still let it react. The live view is put back afterwards (same size, no reflow), or the next session is attached if this one closed.
- **Input:** the view takes the first responder; Return closes, Esc cancels, other keys are swallowed. Clicks, right-clicks, other buttons, scrolling, drops and the cursor (an arrow) stop at it.
- **What cancels it:** selecting another session, ⌘T, ⌘1–9, opening the settings page, or collapsing (a click outside). ⌘W is ignored while it shows. An auto-open never switches sessions while it shows.
- **Why not an NSAlert sheet:** clicking one would activate Poppy, which it never does (§4). Whether that could be avoided couldn't be checked: no synthetic clicks without Accessibility permission.
- **History:** first a dimmed full-panel overlay with an opaque card; then the header and sidebar dimmed with the terminal hidden; then a glass card; the user asked for this one. While building it, the question was once positioned before being added to the view, which shifted it by the sidebar's width (mostly off the panel). The frame is now converted after `addSubview`, and the scripted tests check it (`confirmAligned`, §12.2).

**The sidebar** (`Views/SidebarView.swift`):
- **Shown with 2+ sessions, or when there are past chats** (§7.22), at the left of `ExpandedView` below the header, as tall as `contentHost`. The terminal starts at its right edge (one resize when it appears or changes width). The expanded size the user set includes it.
- **Width:** 168 pt by default, saved per pill with the rail since M25 (§8.2). Its right edge (`SidebarResizeHandle`, the 8 pt strip between the rows and the terminal, with the left-right resize cursor) drags it between 120 and 360 pt, always leaving the terminal at least 240 pt (also re-checked after a panel resize). Dragged narrower than 96 pt it snaps to the **rail**, 44 pt with only the logos; dragging the rail out past that opens it again. A double-click on the edge toggles rail and names. While dragging, the terminal follows at most every 0.05 s (coalesced, like §7.13), and exactly on mouse-up. Width and rail are remembered per pill and saved in the layout (M25). Logs `sidebar: names, N pt` / `sidebar: logos only`. (A header toggle button did this first; the user asked for the drag instead.)
- **Session rows** (28 pt, 2 pt apart, 8 pt from the left like the terminal): the name (12 pt, `labelColor`, truncating) and, at the right, a 6 pt dot in the status color (`AgentStatus.tint`, as the pill; none when idle). An agent other than Claude has its logo (12 pt, tertiary) before the dot. The selected row has a 6 pt rounded `labelColor` 12 % fill, hover 5 %. ⋯ (the row's menu) takes the dot's place on hover, and on the selected row while it has no dot. (Until §7.22 each row had a status-tinted logo, and × on hover.) Tooltip and accessibility label `"<name> — <agent> (<status>)"`, so status isn't color alone. Right-click: Rename…, Restart Agent, Close Session. A click selects; a double-click renames. In the rail: the logo centered, the label as tooltip.
- **Scrolling:** only while the rows don't fit. The scroller, scroll wheel and bounce are off otherwise (`hasVerticalScroller` and `verticalScrollElasticity` follow whether they overflow), and it returns to the top when they fit again. No cap on sessions.
- **No buttons:** the rows fill its whole height. ＋ and ⌄ were in a 28 pt bar at its bottom until the user asked for them in the header (§7.9). Right-clicking the sidebar's background shows nothing.

### 7.18 Several pills (M25)
Several pills can be on screen, each a `PanelController` with its own panel, position, anchor corner, expanded size, sidebar and sessions. `PillManager` (`App/PillManager.swift`, owned by `AppDelegate`) holds them in creation order (`pills`) and the **most recent** one (`recent`, weak): set by `expand()` (via `willExpand`), by opening a pill's context menu, and by `open()` (the menu bar's pill list, New Pill, `poppy`). The menu bar menu, the hotkey's "Most recent pill" and the `poppy` command act on it.
- **Shared, in the manager:** `config` (every global setting: Auto-Open, Usage meters, Agent status, Hotkey opens, and `command`/`cwd` as the defaults for new sessions), `recentDirectories`, `pillDiameter`, the `AgentCatalog`, `hotKeys` (its `onComboChanged` refreshes every pill's settings page), and saving. Pill size, Show Usage and Agent status changes go through `setPillDiameter` / `setShowUsage` (each pill's `usageEnabledChanged()`) / `setStatusHooks` (every session in every pill). Session names are unique across all pills (`uniqueName` checks `manager.allSessions`).
- **One open at a time:** `expand()` first calls `manager.willExpand(self)`, which collapses any other expanded pill; if that one is animating or in a live resize it returns false and nothing expands (logged `expand: another pill can't fold right now`). A click on another pill is therefore a click outside: the open one folds and the clicked one opens (the click-outside monitor never sees clicks on Poppy's own windows; the fold comes from the expand).
- **New Pill** (`newPill(command:directory:show:)`): one session with `config.command` and the default folder (or what's given), placed clear of the others (§7.3), expanded and focused (`open()`) unless `show` is false. Logged `pills: new (N pills)`.
- **Closing a pill's last session** (§7.17) calls `manager.remove(pill)`: `tearDown()` (removes the click-outside monitor, stops the reveal timers, cancels a hotkey recording, ends and detaches every session, drops key status, `orderOut`), then it leaves `pills`; the most recent becomes the last pill. With none left, Poppy stays in the menu bar; New Pill, New Session (menu bar), the hotkey and `poppy` make one. `isRemoved` keeps a late close-question callback off the torn-down views.
- **Hotkey** (`manager.hotkeyPressed()`, §11): ignored while any pill animates; with no pill, a new pill.
- **Usage:** one `UsageMonitor` per pill, with an app-wide cache (§9.7).
- **Debug hook:** pill-level ops in the manager, the rest on `pill` (default the most recent), §12.2.

### 7.19 Dragging sessions between pills (M26)
Sessions move between pills by dragging, with their agent still running: a session keeps its id, name, status and unseen `done`, its view moves to the new pill's `contentHost` when it's next selected, and its status callbacks are rewired to the new pill (`wire`), so its badge, color and Auto-Open follow it. The layout is saved after every move.

**What can be dragged where:**
- **A sidebar row** (only with 2+ sessions; not while animating, renaming or asking to close; after the 3 pt threshold). A row selects on mouse-down, like a browser tab.
  - Over the sidebar: it **reorders** live (`moveSession`; the selected session stays selected). Logs `session: moved "<name>" to row N`.
  - Dropped outside its panel, not on a pill: a **new collapsed pill** centered on the drop point (clamped, §7.4), with the source pill's expanded size and sidebar (`PillManager.move`, `PanelController.init(…adopting:)`). Logs `pills: "<name>" dragged out to a new pill (N pills)`.
  - Dropped on a collapsed pill: it **joins the end** of that pill's sidebar (`giveAway` + `adopt`). The target keeps its position, selected session and collapsed state. Logs `pills: "<name>" dropped onto another pill`.
  - Dropped anywhere else in its own panel: nothing changes but the reorder.
  - The source is never left empty, so its sidebar hides when one session is left.
- **A pill** (§7.8):
  - Dropped on a collapsed pill: **all** its sessions join the end of the target's sidebar (`PillManager.merge`); the target keeps its position, selection and collapsed state; the dragged pill goes (`remove`, which ends nothing: its sessions left first, `giveAwayAll`). Logs `pills: merged a pill of N into one of M`.
  - Dropped on an **open panel** (added at the user's request): the same merge; the panel stays open on the session it showed, and its sidebar appears if it had one session. A collapsed pill over the panel wins.
- Drop targets (`dropTarget(at:excluding:expanded:)`): a collapsed pill under the mouse (not animating); for a pill drag, else an open panel under it (not in a live resize).

**Liquid Glass effects** (`LiquidDrag`, `LiquidOverlay`; only with native glass, `GlassBackgroundView.isLiquid`, and while a pill's glass can be lent, `canLendGlass`). The system merges glass only within one `NSGlassEffectContainerView`, so only within one window. So during a drag the glass of what takes part is drawn by one transparent **overlay window** (one screen's frame, `ignoresMouseEvents`, all Spaces, shadow on: its shadow draws the rims) whose container (`spacing` 28) merges shapes that come close and lets them pull apart like liquid. Each shape is a `LiquidBlob` (an `NSGlassEffectView`) on springs (`GlassShape`: center, size and radius, stepped at 120 Hz with fixed time steps).
- **Lending a pill's glass** (`lend` / `giveBack`): its blob is added at the pill's frame; on the next turn the pill hides its glass (`lendGlass`: `GlassBackgroundView.isGlassHidden`, window shadow off), so nothing flashes. Its content stays in its window, raised a window level above the overlay meanwhile (its level is restored after). Only the glass's backdrop layer is hidden: an `NSGlassEffectView` shows its content through portal layers that hide the content itself, so hiding the view (or the branch with the backdrop) hides the content too; the content has to stay inside the glass, because content beside it doesn't get the glass's dark text over light backgrounds (all checked by screenshot). This is a private structure (`CABackdropLayer`), looked up each time; without it the effects are off and dragging works as below without Liquid Glass.
- **Window levels:** the overlay sits a level above the panels (`.floating` + 1, §5) and lent pills one above it. Ordering a never-activated app's windows relative to each other didn't hold (the overlay's glass covered the pills' logos), so levels are used instead.
- **Open panels never lend their glass.** Glass adapts to what's behind it (light glass and dark content over light backgrounds) only while it's small, or when it grew from small by an animation after being drawn small; a panel's glass grows from its pill, so it adapts, but a copy made at full size in the overlay gets a fixed flatter grey and a brighter rim, so the whole panel changed look whenever a drag started (checked by screenshot over a white window and over photos). Growing the copy from small worked only while visible, which changed the panel for 0.4 s, so the user chose to leave the panel alone (no neck of glass from a panel's edge).
- **A row drag:** while the row is out of the sidebar it's a glass chip (its logo and name, `LiquidBlob` with content) floating above the panel; its row is left blank (`setDraggedRowHidden`). Over the panel it follows the mouse as a row; more than 12 pt outside (`tearMargin`) it becomes a pill under the mouse (the name fades, the logo grows to the pill's size), a row again back over the panel. Back over the sidebar it springs into its slot. Collapsed pills within 120 pt (center to center) join the overlay and flow together with it; they leave past 160 pt; the one a drop would land in swells 3 pt. Logged `drag: "<name>" out of the panel` / `back over the panel`.
  - The drop: back into its row (over the panel, or still within the margin); into a pill: the chip flows into its glass, its content fading, and the target bounces; elsewhere: the new pill is made at its final frame but hidden, the chip lands on it, then the pill shows. The model changes happen at the drop; the animation follows.
- **A pill drag:** pills within 120 pt join the overlay with the dragged one; the dragged glass is set to the window's frame on every move, not on a spring (it trailed the logo and separated from it). The dragged pill's content (logo, usage ring, badge, DEV tag, `setContentAlpha`) fades from 120 pt to 0.6 diameters from the closest pill, and over the last 40 pt before an open panel's edge. Dropped on a pill, its glass flows in and the target bounces.
- **A pill over an open panel:** the panel shows an empty outlined slot at the end of its sidebar for each of the pill's sessions (`setDropPreview`, `SidebarItem.placeholder`). With one session, the sidebar slides in (0.25 s, `ExpandedView.previewSidebar`) and pushes the terminal right without resizing it (no reflow; its right edge goes past the panel meanwhile), and slides away if the pill leaves. On the drop the pill becomes a glass chip with its selected session's logo and name, flying from the pill into the first slot and turning from a circle into a row; then the merge, the slot becomes the row, and the terminal resizes once (`setSidebarWidth`). Logged `drag: "<name>" into an open panel`.
- **Exact frames:** windows are never moved or sized from a spring's values (a spring's last values are a fraction of a point off, and using them grew pills 2 pt per merge in the probe).
- **Without Liquid Glass** (the fallback, or `canLendGlass` false): a dragged row's image floats under the mouse (`DragImageWindow`, above every pill, all Spaces), a pill under it gets an accent ring and fill (`PillView.setDropHighlight`), and a dragged pill dims to 50% over a target; drops work the same, without animation.

**Mechanics:** drags are manual, like the pill drag: the row (or pill) that got the mouse-down keeps getting `mouseDragged` and `mouseUp` after the mouse leaves its window, and pill frames are hit-tested in screen coordinates. A probe confirmed this in a never-activated non-activating panel before M26 (no app activation, the frontmost app unchanged). An `NSDraggingSession` would have needed a pasteboard type and drop registration on collapsed pills. The views that track the mouse never leave their window (moving one out ended the drag in a probe), which is also why content isn't moved out of the glass to lend it.

**Claude's calls, open to change:** the distances and springs above (tuned by screenshot, not yet by feel); a dropped row that hasn't left the panel goes back; an open panel keeps showing its own session after a drop; the chip shows the dragged pill's selected session.

### 7.20 Fade when not focused (M27)
- `fadeWhenInactive` (default false) and `inactiveOpacity` (0.2–0.9, default 0.5), on the Panel card.
- `PanelController.updateFade()`: faded when the setting is on, the panel is expanded, not animating, not key, and the mouse isn't over it (`NSMouseInRect(NSEvent.mouseLocation, panel.frame)`); otherwise full. Called on becoming and resigning key (`didResignKeyNotification` observer), on hover changes, in `finishAnimation()`, at the start of `collapse()` (the collapsed pill never fades) and when either setting changes. So it fades after a click into another app (folding off or pinned), ⌘Tab, or an unfocused Auto-Open.
- **The layer:** `GlassBackgroundView.setFade(_:animated:)` animates the alpha of its `backing` (the `NSGlassEffectView` or fallback, with the pill and expanded view inside), 0.2 s each way, then `refreshShadow()` so the rim (the window shadow) follows. The reveal (§7.16) still owns the `GlassBackgroundView`'s own alpha and the window alpha is never touched, so a Space-swipe reveal while faded ends at the faded opacity.
- **Hover:** a tracking area on `GlassBackgroundView` (`[.mouseEnteredAndExited, .activeAlways, .inVisibleRect]`, since Poppy is never active) calls `onHoverChange` → `updateFade()`. A faded panel is fully interactive.

### 7.21 Hide the pill (M27)
- `hidePill` (default false), on the Panel card: while collapsed, no pill is on screen. `PanelController.isPillHidden`; `hidePill()` orders the panel out (logs `pill: hidden`), `showHiddenPill()` clamps `pillFrame`, sets the frame and orders it front (`pill: shown`). With several pills all hide; opening one shows only that one.
- **When:** at launch the pill isn't ordered front (except a pill made from a dragged row, which shows until it's opened and folded once); a collapse ends right after the frame animation by hiding it instead of fading the pill in; turning the setting on hides collapsed pills at once, off shows them (`hidePillChanged`; a pill mid-animation is handled at the collapse's end).
- **Opening:** `expand()` calls `showHiddenPill()` right after `willExpand`, so every path that opens the panel brings it back at its saved position and corner: the hotkey, the menu bar's **Show** and pill list (§7.12), `poppy`, Auto-Open, a busy-session close.
- **Elsewhere:** `activeSpaceDidChange` doesn't order a hidden pill front; the occlusion observer ignores it (not visible); hidden pills are never drop targets nor liquid-overlay guests (§7.19), so dragging onto one isn't possible (accepted; turning the setting off brings them back).
- **Status while hidden:** with the setting on (only then), `PillManager.updateMenuBarIcon()` (called from every pill's `sessionsChanged()` and on visibility changes) sets the status button's `contentTintColor` to the most urgent status's tint across all sessions (waiting orange > working blue > done green; nil when idle, so the template image keeps its light and dark look), and the tooltip to "Poppy" plus one line per session that needs you ("api (needs input)"). With the setting off: no tint, tooltip "Poppy" (the user's M14 choice).
- **App Nap:** while every pill is hidden, `PillManager` holds a `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, …)` token (logs `pills: all hidden`), ended when one shows, a pill is removed, or at quit (`terminateAll`).
- Prior art: the archived `eae112e` (close to the menu bar); only its order-out, activity token and nap idea were reused, not its reopen handling.

### 7.22 Folders and past chats in the sidebar
The user asked for the sidebar to organize chats like the Claude desktop app's: by folder, with conversation titles, past chats included (2026-12-28).

- **Folders** (`SidebarGroup.build`, a pure function): a header per folder (its name, a chevron, the path as tooltip), its open sessions in their order, then its past chats, newest first, then "Show N more" (until Poppy quits). It lists at most three, from the last 7 days; "Show N more" has the rest, up to 30 days. A folder with no open session and no chat from the last 7 days is left out. (First five from 30 days; the user found that too many.) Folders with open sessions come first, in the sessions' order, then the others by their newest chat. A worktree (`…/.claude/worktrees/<name>`) goes under its repository; the home folder and the Claude app's scratch folders under "No folder"; web sessions under "Web".
- **Folding:** a click on a header, for every pill; saved as `collapsedFolders` in state.json. A folded folder's header shows its sessions' most urgent status dot. Selecting a session unfolds its folder.
- **Order:** `sessions` keeps its own order; only the display is grouped. ⌘1–9 count the rows as they show. A row drag reorders within its folder (`rowSlot(atScreen:dragging:)`), without changing the folders' order. A dropped pill's empty slots show at the top.
- **The rail** shows only the open sessions' logos. (The user tried a slide-out on hover with the full list over the terminal, and didn't like it.)
- **Chats** (`ChatHistory.scan`, off the main thread): Claude Code's transcripts, `<CLAUDE_CONFIG_DIR or ~/.claude>/projects/<folder>/<id>.jsonl`, which the Claude app's Code tab writes too. The last 30 days, at most 100, only where the folder still exists. Only the first and last 256 KB are read (the last 2 MB if there's no title there), and only for files that changed. Undocumented format, so anything unreadable is skipped. Fields used: `ai-title`/`aiTitle`, `custom-title`/`customTitle` (wins), `cwd`, `entrypoint` (`sdk-…`, i.e. `claude -p`, is skipped), `isSidechain` (subagents, skipped), and the first typed prompt when there's no title. A conversation of only slash commands isn't listed. The folder is the `cwd` whose encoded form is the transcript's folder name, since that's where `claude --resume` looks.
- **When it's read** (`ChatLibrary`, one per app): at launch, when a panel opens, every 10 s while one is open, when a session's conversation changes, and when a turn ends.
- **Names:** a session is named by the user's name, else its conversation's title (`chatTitle`), else the folder as before. A restart (a new conversation) drops the title.
- **Opening a chat** (a click): a new session with `claude --resume <id>` (§9.16) in the chat's folder, using `config.command` if that's Claude, else the first Claude agent in the list. While it's open in a session it isn't listed as a past chat. Poppy can't tell that a chat is open in another app.
- **Only Claude** has past chats; Codex, Antigravity and opencode sessions show while open.

## 8. Configuration and state

The directory is `~/.config/poppy/`, created with intermediate directories if missing. Both types are `nonisolated struct … : Codable, Sendable`.

### 8.1 `Config` (`config.json`, user-edited, read at launch only; introduced in M4; Poppy writes only `hotkey` (M10), `command` (M12), `autoOpenOnInput`, `autoOpenOnDone`, `autoOpenFocus` (M14), `showUsage` (M15), and `cwd` (M16))
```json
{ "command": "claude", "cwd": "~", "hotkey": "ctrl+opt+space" }
```
Flags (M14; a missing or wrongly typed value falls back to the default, never failing the file): `"statusHooks": true` (install status hooks, §9.6; false disables them and Auto-Open), `"threads": true` (§9.19), `"autoOpenOnInput": false`, `"autoOpenOnDone": false`, `"autoOpenFocus": true`, `"foldOnPrompt": false` (§7.15; the settings page writes these four, and `statusHooks` since M22). `"showUsage": true` (M15, §9.7; written by the settings page). `"hotkeyTarget": "recent"` (M25, §11: `recent`, `urgent` or `cycle`, the `HotkeyTarget` enum; any other value is `recent`; written by the settings page). M27 (all written by the settings page, all applied at once, numbers clamped to their range): `"foldOnClickOutside": true` (§6.3), `"fadeWhenInactive": false`, `"inactiveOpacity": 0.5` (0.2–0.9, §7.20), `"hidePill": false` (§7.21), `"glassAppearance": "automatic"` (`automatic` / `light` / `dark`, `GlassAppearance`, §10; added after M29), `"terminalFont"` (a PostScript name; missing or null = System Mono), `"terminalFontSize": 13` (9–24, rounded), `"terminalTheme": "dark"` (`dark` / `light` / `system`, `TerminalTheme`), `"terminalOpacity": 0.8` (0.3–1.0), `"cursorStyle": "block"` (`block` / `bar` / `underline`, `CursorShape`), `"cursorBlink": true` (SwiftTerm's own default is a blinking block, so this keeps the old look), `"copyOnSelect": false` (§9.1), `"confirmQuit": true` (§4). M28 (written by the settings page): `"actHotkey": ""` (Act on Selection's hotkey, none by default, §9.14) and `"actCleanup": "next"` (`next` / `timer` / `keep`, `ActCleanup`). M29: `"actEnabled"` (Act on Selection on; missing, it's true when `actHotkey` is set, so an existing hotkey keeps working) and `"introShown": false` (the intro ran, §9.15). Send Selection (§9.17, written by the settings page): `"sendHotkey": ""` and `"sendEnabled"` (missing, true when `sendHotkey` is set). `"autoUpdate": true` (§12.4; not on the settings page). The defaults file written on first launch contains these flags too (not `terminalFont` while nil).

Optional, user-written only (M12): `"agents": [{ "name": "Claude (skip perms)", "command": "claude --dangerously-skip-permissions" }]`, extra entries for the Agent submenu (§9.5). It's `var agents: [AgentProfile]?`; the synthesized encoder omits it when nil, so the defaults file doesn't contain it. Decoding it can't fail the whole file: if it doesn't decode (e.g. an entry without `name`), log `config.json "agents" is invalid, ignoring it` and use nil; entries whose `name` or `command` is blank after trimming are dropped.

**Decoding**
- A hand-written `init(from:)` uses `decodeIfPresent` for each key, falling back to the defaults above. Unknown keys are ignored.

**Saving one key** (`static func saveValue(_ value: Any, forKey key: String) -> Bool`, any JSON value; `HotKeyManager.record` calls it with its `configKey` (`"hotkey"`, or `"actHotkey"` since M28; `saveHotkey(_:)` until then), the agent switch (M12, §9.5) with `"command"`, and `toggleAutoOpen` (M14) with the autoOpen flags; a value that isn't valid JSON is refused with a log line, never an exception)
- Read config.json with `JSONSerialization` as a `[String: Any]`, set only `key`, and write it back (pretty-printed, sorted keys, unescaped slashes, atomic). Every other key and value, including unknown keys, is kept as written; the `POPPY_COMMAND` override is never written.
- The live copies of the config are `PanelController.config` (its `command` changes on an agent switch, §9.5) and `TerminalSession`'s own `config`. `AppDelegate.config` is not updated after launch, and nothing reads it after launch.
- Logs `saved <key> <value> to <path>`, or the failure.
- If the file is missing, write `{"<key>": …}` alone (the other keys fall back to defaults on load).
- If the file exists but can't be read or isn't a JSON object: log it, don't touch the file, return false.

**Load rules**
- **File missing:** write the defaults (pretty-printed, sorted keys) and use them.
- **File exists but doesn't parse:** `appLog` the error and use the defaults. The file is **not** overwritten.

**Field rules**
- `POPPY_COMMAND` env var: if set and non-empty, it replaces `command`.
- If `command` (after the override) is empty or only whitespace: log it and use `claude`.
- `cwd` (written by a directory change, §9.8, as `Config.abbreviate(path)`: the home directory as `~`):
  - `"~"` becomes the home directory, and a prefix of `"~/"` becomes home + the rest. Nothing else is expanded.
  - If the result isn't an existing directory, log it and use the home directory.
- `command` is a shell command string (§9.2).

### 8.2 `PanelState` (`state.json`, app-written; `recentDirectories: [String]?` added in M16, §9.8; `pills` in M25; `collapsedFolders: [String]?`, §7.22; `parentChats: [String]?` and `parentSessions: [String: String]?`, §9.19)
**The layout (M25).** `pills: [SavedPill]?`, `SavedPill { origin: SavedPoint?, expandedSize: SavedSize?, sidebarCollapsed: Bool?, sidebarWidth: Double?, selected: Int?, pinned: Bool? (M27, written only when true, §6.3), sessions: [SavedSession] }`, `SavedSession { command, cwd (~-abbreviated), name: String?, conversation: String?, id: String?, parent: String?, branch: String?, task: String?, isParentChat: Bool? (the last five §9.19) }` (`name` only when the user chose it; default names are worked out again at launch, so they can renumber; `conversation` since §9.16). `PillManager.saveLayout()` writes everything (each pill's `savedPill`), plus `pillOrigin` and `expandedSize` from the first pill so an older build still reads the file, `pillDiameter` and `recentDirectories` (global). Saved after every layout change: a session added, closed, selected, renamed, or its agent or folder changed; a pill created, removed, moved or resized; the sidebar toggled or dragged; plus the triggers below, and at quit.
- **At launch:** each saved pill with sessions becomes a pill (one with none is dropped), each session started, resuming its saved conversation if it has one (§9.16), the saved one selected; all collapsed. Its origin is used if it's still on a screen (clamped), else a free spot (§7.3). A session whose folder is gone starts in the home folder (logged by `resolvedWorkingDirectory`). No `pills` (a file from before M25) or an empty list: one pill from `pillOrigin`, `expandedSize` and config.json's `command`/`cwd`. The first pill is the most recent.

Before M25 (still read):
```json
{ "pillOrigin": { "x": 1200, "y": 16 }, "pillDiameter": 44, "expandedSize": { "width": 760, "height": 480 } }
```
- `pillDiameter: Double?` (M13, §7.14) and `expandedSize: SavedSize?` (M13, §7.13; `nonisolated struct SavedSize: Codable, Sendable { var width: Double; var height: Double }`) are optional, so older files still load; nil means the default. `saveState()` always writes all three (since M25 it calls `manager.saveLayout()`).
- `pillOrigin` is a `nonisolated struct SavedPoint: Codable, Sendable { var x: Double; var y: Double }` (not `CGPoint`, whose Codable form is an array).
- **Saved after:**
  - every drag end (pill or header)
  - a hotkey screen move (§11)
  - a screen-change clamp that moved the frame
  - the end of a live resize (§7.13) and a pill size change (§7.14)

  The saved origin is always the pill origin (`pillFrame.origin`, for the current diameter); `pillDiameter` and `expandedSize` are the current values.
- **At launch:**
  - If the file is present and a `pillSize` rect (the loaded diameter) at that origin intersects any screen's `visibleFrame`, use it, clamped in `screen(for:)`.
  - Otherwise, use the default position (§7.3).
- Read and write failures are logged and otherwise ignored.

## 9. Terminal (M5)

SwiftTerm v1.20.0 APIs (checked in source):
- `open class LocalProcessTerminalView`
- `open func send(source: TerminalView, data: ArraySlice<UInt8>)`
- `startProcess(executable:args:environment:execName:currentDirectory:)`
- `public internal(set) var process: LocalProcess!`, with `process.shellPid: pid_t` and `process.running: Bool`
- `nativeBackgroundColor`, `nativeForegroundColor` and `backgroundOpacity`
- `processDelegate: LocalProcessTerminalViewDelegate?`

Callbacks arrive on the main queue.

### 9.1 View
`TerminalSession` owns one `PoppyTerminalView: LocalProcessTerminalView` at a time and is its `processDelegate`. It implements all four protocol methods:

| Method | Behavior |
|---|---|
| `sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int)` | `appLog("terminal size \(cols)x\(rows)")` |
| `setTerminalTitle(source: LocalProcessTerminalView, title: String)` | no-op |
| `hostCurrentDirectoryUpdate(source: TerminalView, directory: String?)` | no-op |
| `processTerminated(source: TerminalView, exitCode: Int32?)` | see §9.3 |

Each callback returns early if `source !== currentView`.

**`init(config: Config)`** keeps its own copy of `config`, computes the launch spec (executable, args, env, cwd; §9.2) and stores it; `restart()` recomputes it (re-readying the status hooks, §9.6), so `switchTo(command:directory:)` (§9.5, §9.8) only sets the command and directory and restarts.

**`attach(to host: NSView)`**
- Stores `host` (weak).
- Creates the view with `frame = host.bounds` and `autoresizingMask = [.width, .height]`.
- Adds it to `host` and starts the process.
- Called once by `PanelController.init`, so the agent starts at app launch, not at first expand.
- `host` follows the ExpandedView's size, which changes only deliberately (§7.7, §7.13), so the terminal follows user resizes (at most ~20 times a second while dragging) and never resizes during animations.

**View configuration** (since M27 from the settings, `TerminalLook` in `Terminal/TerminalLook.swift`, built from the session's config copy and applied by `TerminalLook.apply(to:previous:)` at creation and live)
- `font`: `terminalFont` at `terminalFontSize` (`NSFont(name:size:)`), else `NSFont.monospacedSystemFont(ofSize:weight: .regular)` (System Mono, 13 pt by default; a font that isn't installed falls back to it, logged once). Setting it only when it changed; SwiftTerm's font setter recomputes the cell size and resizes the terminal, so a font or size change reflows each view once (one SIGWINCH).
- Colors (`TerminalPalette`): `.dark` is the old look, `nativeForegroundColor = NSColor(white: 0.92, alpha: 1)`, `nativeBackgroundColor = NSColor(white: 0.05, alpha: 1)`, the caret in the foreground color (SwiftTerm's unset default; its `selectedControlColor` fallback is the blue accent), SwiftTerm's selection color and its Terminal.app ANSI palette (`Color.terminalAppColors`). `.light`: foreground white 0.12, background white 0.97, cursor white 0.25, selection (0.66, 0.80, 1.0), and a darkened ANSI palette so yellow, cyan and "white" stay readable. Installed with `nativeForegroundColor`, `nativeBackgroundColor`, `caretColor`, `selectedTextBackgroundColor` and `installColors` (16 colors), only when the palette changes (`PoppyTerminalView.appliedPalette`). **Follow system** picks dark or light from `NSApp.effectiveAppearance` (not the view's: the glass switches its content's look over light backgrounds); `PillManager` observes `NSApp.effectiveAppearance` (KVO) and calls every session's `appearanceChanged()`.
- `backgroundOpacity = terminalOpacity` (0.80 by default), set after the background color (which carries the alpha): only the default background is translucent, so the glass shows through behind the text; at 1.0 it's solid.
- Cursor: `terminal.setCursorStyle` with the `CursorStyle` for shape and blink (`blinkBlock`, `steadyBar`, …), only when it changed. The agent can still change it with escape sequences; a settings change sets it again.
- Live changes: `PillManager.applySetting` / `zoomTerminal` → `lookChanged()` → every session's `setLook(from: config)`, which copies the look keys and `copyOnSelect` into its config and applies the difference to its current view (attached or not). New sessions get it from `makeSession`'s config.
- **Zoom** (⌘+ / ⌘= / ⌘– / ⌘0, §6.2): `manager.zoomTerminal(step)` changes the one saved size for all terminals (0 resets to 13).
- **Copy on select** (`copyOnSelect`): `PoppyTerminalView.mouseUp` calls `super`, then, if the selection is active and non-empty, `copy(self)` (as ⌘C). Only when a selection ends (after a drag or a double-click), never on a drag step; a plain click clears the selection, so it copies nothing.
- Do not enable SwiftTerm's Metal renderer (it's off by default).
- Hide the scroller: SwiftTerm's `NSScroller` is a private subview, so set `isHidden = true` on every `NSScroller` in `view.subviews`, then call `view.setFrameSize(host.bounds.size)` before `startProcess` so the columns are re-fitted (SwiftTerm reserves no scroller width when it's hidden and never un-hides it; checked in v1.20.0). Trackpad scrollback still works.

### 9.1a Command-key line editing
SwiftTerm routes Command-key presses through `interpretKeyEvents` and ignores the resulting text-editing commands. Its `keyDown` is `public`, not `open`, so `PoppyTerminalView.performKeyEquivalent` (which SwiftTerm doesn't override, and which AppKit calls before `keyDown` for Command keys) intercepts key-down events, only while the view is first responder, whose modifiers (among command/shift/control/option) are exactly `[.command]` and sends these bytes through `send(source:data:)`, matching Ghostty's defaults: ⌘⌫ (keyCode 51) → `0x15` (^U), ⌘← (123) → `0x01` (^A), ⌘→ (124) → `0x05` (^E). ⌥-arrows and ⌥⌫ already work through SwiftTerm's option-as-meta handling.

### 9.2 Spawning (`ShellEnvironment`, `nonisolated enum` with static functions)
- **`executable`:** `$SHELL` from `ProcessInfo.processInfo.environment` if it's an absolute path and `FileManager.isExecutableFile(atPath:)` is true. Otherwise `/bin/zsh`.
- **`args`:** `["-l", "-i", "-c", command]`, **no `exec`**. With `-i`, `.zshrc` is sourced before the `-c` string is parsed, so aliases and shell functions (e.g. `alias claude=~/.claude/local/claude`) work, as do compound commands. The shell stays as the agent's parent; §9.4 signals the whole process group.
- **`execName`:** `nil`.
- **`currentDirectory`:** the resolved `cwd` (§8.1).
- **Environment**, sent as `["KEY=VALUE"]`. Start from `ProcessInfo.processInfo.environment`, then:
  - Always set `TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=Poppy`, and `SHELL=<executable>`.
  - Set `LANG=en_US.UTF-8` only if `LANG` is unset or empty.
  - Set `HOME` (`NSHomeDirectory()`), `USER` and `LOGNAME` (`NSUserName()`) each only if unset or empty.
  - `POPPY_STATUS_FILE` is added per start by `TerminalSession` (§9.6), not here.
  - Remove `POPPY_COMMAND`, `TERM_PROGRAM_VERSION`, `TERM_SESSION_ID`, `CLAUDECODE` and `CLAUDE_CODE_ENTRYPOINT` (the launching terminal's identity, and a parent Claude Code session when started via `swift run` from one). Since M28 also `POPPY_STATUS_FILE`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_CODE_SESSION_ATTENDED`, `CLAUDE_CODE_MESSAGING_SOCKET`, `CLAUDE_CODE_MESSAGING_TOKEN`, `CLAUDE_CODE_EXECPATH`, `CLAUDE_PID` and `CLAUDE_EFFORT`: Poppy Dev started by `dev.sh` from a Claude Code session in the installed Poppy inherited them, so its agents ran as that session's child sessions and, since the inherited `POPPY_STATUS_FILE` came before the session's own, reported their status to the installed Poppy's pill (Poppy Dev's pills stayed idle). User settings such as `CLAUDE_CODE_USE_BEDROCK` are kept.

### 9.3 Exit and restart
- **`processTerminated`:**
  - Set `exited = true`; stop status polling and set `idle` (§9.6).
  - Feed this into the terminal: `currentView.feed(text: "\r\n[Poppy] process exited (\(desc)). Press Enter to restart.\r\n")`, where `desc` is `code N` or `signal N`. SwiftTerm passes the **raw `waitpid` status** as `exitCode` (checked in v1.20.0: exit 3 arrives as 768), so decode it: `status & 0x7f == 0` means exited with code `(status >> 8) & 0xff`, otherwise it was killed by signal `status & 0x7f`. A nil `exitCode` is reported as `signal`.
- **`PoppyTerminalView.send(source:data:)`** (the outgoing path: keystrokes and terminal-generated replies):
  - If `session?.exited == true`: drop the data. If it contains byte 13, defer with `DispatchQueue.main.async` (`restart()` removes this very view, which is still on the stack in `keyDown`), and inside the block restart only if `session.exited` is still true and `session.focusView === self` (so repeated Enters can't kill the fresh agent).
  - Otherwise, call `super`.
- **`restart()`** (doesn't wait for the old process):
  1. `terminateChild()`.
  2. Remove the old view from `host`.
  3. Create and start a new view (same as `attach`), set `exited = false`.
  4. Call `onViewReplaced?()`, a closure set by `PanelController`. If the panel is expanded, it makes `session.focusView` the first responder.

### 9.4 Terminating the child
`terminateChild()`, when `currentView.process.running` and `shellPid > 0`:
1. `kill(-shellPid, SIGHUP)`. The shell leads its own group after `forkpty`; with `-i` the agent may be in a separate job group, but it still gets SIGHUP when the shell (the pty's session leader) exits.
2. Only if that returns −1: `kill(shellPid, SIGHUP)`.

It's called from `restart()` and `applicationWillTerminate`, and first removes the status file (§9.6). In `restart()` only, after signalling, reap the old child on a global queue: poll `waitpid(pid, &st, WNOHANG)` every 50 ms for up to 1 s (stop on any non-zero result, including -1/ECHILD if SwiftTerm already reaped it); if it's still alive, `kill(-pid, SIGKILL)`, `kill(pid, SIGKILL)`, then a blocking `waitpid`.

### 9.5 Switching agents (M12)
Chosen from the Poppy menu's **Agent ▸** submenu (§7.10). The conversation is **not** carried over: the old agent is ended and the new one starts fresh (carrying context over may come later).

**`AgentProfile`** (`Terminal/AgentCatalog.swift`, `nonisolated struct … Codable, Sendable, Equatable`): `name`, `command`, and `probeWord: String?`, the word checked with `command -v`: the command's first word after any leading `NAME=value` assignments, with a leading `~/` expanded to the home directory. Nil (can't tell, treated as installed, not probed) for an empty command or a word containing a quote, `$`, backtick or backslash.

**`AgentCatalog`** (owned by `PanelController`):
- `builtIns`: Claude Code (`claude`), Codex (`codex`), Antigravity (`agy`, M19, §9.11), opencode (`opencode`). (Gemini CLI, `gemini`, was a built-in from M12 until it was removed after M19 at the user's request.)
- `AgentCatalog.init(launchCommand:)` keeps the command Poppy launched with (`PanelController.init` passes `config.command`).
- `profiles(for: config)`: the built-ins, then `config.agents` in order, skipping any whose command equals one already listed (`same(_:_:)`: equal after trimming spaces). Then the current command and the launch command, each if not already listed, are inserted **first** (current before launch) as `AgentProfile(name: <its pillTitle>, command:)`. So the running agent is always listed and checked, and a custom launch command (e.g. `aider`) stays available after switching away from it.
- **Installed check:** `refreshIfNeeded(profiles)` (called from `PanelController.init` and each time the menu is built) runs a background probe of the profiles' `probeWord`s if none has run, the last is over 60 s old, or there are words not yet probed (and none is already running, and there's at least one word). `ShellEnvironment.probeSpec(script:)` gives the agent's own shell, `-l -i -c`, environment and home as working directory, so PATH, aliases and functions match what the agent would see. The script loops over the single-quoted words: `command -v "$c" >/dev/null 2>&1 && printf 'POPPY_AGENT:%s\n' "$c"`; only lines with that marker count, so dotfile output is ignored. A result shows the next time the menu opens; on success, log `agents installed: …`; a failed or timed-out probe leaves the previous result unchanged.
  - **Running the probe** (`runProbe`, on a global queue): `posix_spawn` with `POSIX_SPAWN_SETSID` (its own session, so no controlling terminal: under `swift run` it can't print to, or stop, the launching terminal) and `POSIX_SPAWN_CLOEXEC_DEFAULT` (no inherited descriptors, e.g. the agent's pty); stdin and stderr `/dev/null`, stdout a pipe; `chdir` via `posix_spawn_file_actions_addchdir_np`.
  - It reads the pipe non-blocking (`poll`, 100 ms) **until the shell exits** (`waitpid` `WNOHANG`), then drains once more; it doesn't wait for EOF, since a background job started by the dotfiles may keep the pipe open (verified with a test shell that leaves `sleep 30` running). A shell killed by a signal counts as a failure.
  - After 5 s: log `agent probe timed out`, `SIGKILL` the process group (`kill(-pid)`) and the shell (interactive shells ignore SIGTERM), reap it, and fail (verified with a test shell that ignores SIGTERM).
  - `isInstalled(profile)`: nil if the profile has no `probeWord` or no successful probe has included it (both treated as installed), else true/false.

**The submenu** (`makeAgentMenu()`, rebuilt with the menu each time it opens): stores the list in `menuAgents`, then one item per profile: title `name`, or `name + " (not installed)"`; `image` = `HarnessLogo.image(for: Harness(command:), points: 16)` (the Poppy flower for unrecognized commands); `state = .on` for the running command; `tag` = index; action `selectAgent(_:)`. Disabled if not installed, unless it's the running one.

**`switchAgent(to:)`** (`selectAgent` looks the profile up by tag):
1. Return if there's no session or the profile's command is the running one (use Restart Agent to restart).
2. `changeAgent(command: profile.command, directory: workingDirectory)` (M16, §9.8): `config.command = …` (`PanelController.config` is a `var`), `pillView.update(harness:title:)` (new logo, tooltip and accessibility label), `Config.saveValue(command, forKey: "command")` (so the next launch starts it; a `POPPY_COMMAND` env var still overrides it at launch), then `session.switchTo(command:directory:)`: sets its own `config.command`/`cwd`, then `restart()` (§9.3), which recomputes and logs the `LaunchSpec`, ends the old agent, starts a new view and refocuses it if expanded; then `usage.setCommand` (§9.7). (Before M16: `session.switchCommand(to:)` and the header showed `pillTitle`.)

### 9.6 Agent status hooks (M14)
Modeled on platoon's status feed and claude-popup's hooks. **`AgentStatus`** (`Terminal/AgentStatus.swift`): `idle`, `working`, `waiting` (blocked, needs the user), `done` (finished a turn). `tint` (pill logo only): nil (normal), `.systemBlue`, `.systemOrange`, `.systemGreen`.

**Channel.** Each agent start gets a fresh file `~/.config/poppy/run/status-<poppy pid>-<generation>` (created empty; `generation` is a `static` counter shared by all sessions since M24, so two sessions never get the same file and report into each other; it was per session before, and every first start was `-1`), passed to the child as `POPPY_STATUS_FILE` (appended to the launch environment in `startNewView`). A hook writes one word into it. The file is new per start, so an old agent that's still dying can't report into the new one. `terminateChild` removes it; at launch, `status-*` files whose Poppy pid is no longer running are deleted.
- **Polling** (`TerminalSession`): a 0.25 s `Timer` added to the main run loop in `.common` modes (so it keeps running during menus and live resize). It acts only when the file's modification date differs from the last one acted on (a hook rewriting the same word is still a new report), reads the word, ignores anything that isn't a status (empty, mid-write), and sets it. The file is never truncated by Poppy, so no report can be lost between reading and clearing.
- `setStatus` logs `status: a -> b` and calls `onStatusChange` only on a change. A new start sets `idle` (before creating the file, so even if that fails the old agent's status isn't left showing). When the agent exits (`processTerminated`), polling stops (so a report written just before exit can't change the status, or auto-open, for a dead agent; the file stays until the next start or quit) and the status is set to `idle`. `markDoneSeen()` turns `done` into `idle` locally.

**Hook command** (every agent): `[ -f "$POPPY_STATUS_FILE" ] && printf %s <status> > "$POPPY_STATUS_FILE"; exit 0`. It's a no-op outside Poppy (unset variable), so global entries are inert for other sessions, and it only writes to an existing file, so a dying agent can't recreate a file Poppy removed.
- **Limitations:** every descendant of the agent inherits `POPPY_STATUS_FILE`, so e.g. `codex exec` or `agy -p` run from Claude's Bash tool can report `done` mid-turn through their global hooks (for Antigravity also the IDE or desktop app if launched from Poppy's terminal, and its folder-trust prompt isn't reported; §9.11). An Esc interrupt (and usually a denied permission) fires no Claude `Stop`, so the pill can stay blue or orange until the next prompt. `POPPY_STATUS_FILE` is also the marker for recognizing Poppy's entries.

**Installing** (`StatusHooks.prepare(command:)`, called by `TerminalSession` when computing the launch spec: at init, on each agent switch, and on each restart; only if `config.statusHooks`). With `statusHooks` false there is also no status file, no `POPPY_STATUS_FILE` and no polling, so no status or auto-open, even if old entries remain in other tools' configs. So a tool's config is only touched when that agent is actually started in Poppy. It returns the command to run:
- **Claude:** writes `~/.config/poppy/claude-hooks.json` and returns the command with `--settings '<path>'` inserted **right after the executable word** (`insertAfterExecutable`: after any leading `NAME=value` words (`Harness(command:)` also skips them, so `FOO=1 claude` is Claude), and before a shell operator glued to the word, so `claude; exec zsh`, `claude|tee log`, `claude -- "prompt"` and `claude # note` all pass it to claude; tested). Claude layers it over the user's settings; nothing global is touched. If the command already contains `--settings`, that's logged (the user's later flag may override Poppy's, disabling status). Events: SessionStart with matcher `startup|resume|clear` → idle (not `compact`, which fires mid-turn after auto-compaction); UserPromptSubmit, PreToolUse, PostToolUse → working; Notification with matcher `permission_prompt` → waiting (not `idle_prompt`, Claude's ~60 s idle notice); PermissionRequest → waiting; Stop → done. Other events use matcher `.*`.
- **Codex:** merges into `$CODEX_HOME/hooks.json` (default `~/.codex`): SessionStart → idle; UserPromptSubmit, PreToolUse, PostToolUse → working (PostToolUse, found in the installed Codex binary, reports working again after the user approves a tool); PermissionRequest → waiting; Stop → done. Codex asks the user to approve new hooks once (it records approval per entry position). Since Codex 0.159 the TUI attaches to a shared app-server daemon by default, and hooks run in that daemon, whose environment (started outside Poppy) has no `POPPY_STATUS_FILE`; so Poppy inserts `--no-daemon` after the executable word (unless the command already has it), making the hooks run in Poppy's child process.
- **Gemini CLI:** removed after M19 at the user's request (Google replaced it with the Antigravity CLI for personal accounts, §9.11). Poppy no longer writes `~/.gemini/settings.json`; entries it merged there earlier stay and are inert (no `POPPY_STATUS_FILE` outside Poppy). `mergeHooks` lost its `matcherEvents` parameter, which only Gemini used: every merged entry gets `"matcher": ".*"`, as Codex's always did.
- **opencode:** writes the Poppy-owned plugin `$XDG_CONFIG_HOME/opencode/plugins/poppy-status.ts` (default `~/.config`; only if its content differs): `session.created` → idle and `session.idle` → done for the root session only (a `session.created` with `info.parentID` is a subagent and ignored; the first root's id is remembered and other sessions' `session.idle` is ignored, so a finishing subagent doesn't report done mid-turn), `chat.message`, `tool.execute.before` and `tool.execute.after` → working (after runs once an approved tool finishes), `permission.ask` and the `permission.updated` / `permission.asked` events → waiting; it returns `{}` unless `POPPY_STATUS_FILE` is set.
- **Antigravity** (M19): writes the Poppy-owned plugin folder `~/.gemini/config/plugins/poppy-status/` (§9.11).
- **`.other`:** nothing (the file and variable still exist, so a custom command can report).
- **Environment:** `CODEX_HOME` and `XDG_CONFIG_HOME` are read from Poppy's own environment (empty counts as unset, a leading `~` is expanded). A value exported only in the shell's dotfiles isn't seen by a Finder-launched Poppy, so hooks would go to the default location.
- **Merging** (Codex): **additive only**, platoon's rule. For each event, skip it if any entry already contains the marker; otherwise append `{"matcher": ".*", "hooks": [{"type": "command", "command": …}]}` (without `matcher` for Gemini's non-tool events). Nothing is removed or reordered (Codex's approvals are per position), and the values of all other keys are kept, but the file is re-serialized (pretty-printed, sorted keys; noisy in a dotfiles repo). If the file isn't a JSON object (including JSONC with comments), or `hooks`/an event has an unexpected shape, nothing is written (logged). Written atomically **through symlinks** (`resolvingSymlinksInPath`, for dotfile managers), keeping the file's POSIX permissions.
- **Upgrades:** an event with any entry containing the marker counts as installed, so a future change to the command text wouldn't update existing entries. Not needed yet; a versioned marker would be the way. Idempotent (verified on a copy of a real `hooks.json`: each event gained exactly one entry, the existing ones were unchanged, and a second run added nothing).

### 9.7 Usage meters (M15)
Modeled on platoon (`usage.rs`, `codex_usage.rs`, `UsageFooter.tsx`). Shows how much of the running agent's subscription limits is left: the footer (§7.9) shows both windows, the pill ring (§7.11) the short (5-hour) one. Claude, Codex and (M20, §9.12) Antigravity have a source; for opencode and `.other` there's no footer and no ring.

**Model** (`nonisolated struct`s): `UsageWindow { usedPercent: Double (0–100, clamped), resetsAt: Date?, minutes: Int? }` with `label` (`minutes` 300 → `"5h"`, 10080 → `"7d"`, other → `"<h>h"` / `"<d>d"`, nil → the slot's default: `"5h"` short, `"7d"` long); `UsageReport { short: UsageWindow?, long: UsageWindow?, fetchedAt: Date }`. A report is **stale** (due for a fetch) once any window's `resetsAt` has passed, or 15 min after `fetchedAt`. What's shown is `current(at:)`: windows whose `resetsAt` has passed are dropped (their numbers no longer apply, platoon's rule) and the rest kept; nil after 15 min or when no window is left. A successful fetch with nothing current shows "unavailable" with the reason "no current usage reported" (review fix: a window reported as already reset must not hide the other one or read as "loading" forever).

**Claude** (M15–M20: Keychain token + `api.anthropic.com/api/oauth/usage`; from M21: `claude -p /usage`, §9.13).

**Codex** (`CodexUsage.fetch(command:)`): runs `<prefix> app-server` through the login shell (`ShellEnvironment.probeSpec`, so PATH/nvm match the agent), where `<prefix>` is the running command up to and including its executable word (`StatusHooks.executablePrefix`, shared with `insertAfterExecutable`; keeps `CODEX_HOME=…` assignments). Via `ChildProcess.run` (new session, 10 s timeout, then SIGKILL to the group): writes three JSON-RPC lines to stdin — `initialize` (id 0, clientInfo `poppy`), `initialized`, `account/rateLimits/read` (id 1) — and stops (killing the group) as soon as a stdout line parses as JSON with `"id": 1`. `result.rateLimits.primary` → short, `.secondary` → long (`usedPercent`, `resetsAt` unix seconds, `windowDurationMins`); an `error` (e.g. API-key login: "chatgpt authentication required") → failure with its message.

**`ChildProcess.run(_:label:input:timeout:until:)`** (`nonisolated`; M15, extracted from the M12 probe): posix_spawn with `SETSID | CLOEXEC_DEFAULT`; its pipes are `FD_CLOEXEC` in Poppy (so an agent started meanwhile doesn't inherit them); stdin `/dev/null` or a pipe holding `input` (`F_SETNOSIGPIPE`, kept open until the end), stdout a pipe, stderr `/dev/null`; polls stdout every 100 ms; returns the output when `until(output)` is true (then closes stdin, gives the process up to 1 s to exit on its own, e.g. so Codex can finish writing its files, then SIGKILLs the group) or when the process exits (status included); nil on spawn failure or timeout (logged with `label`). `waitpid` is retried on EINTR. `AgentCatalog.runProbe` now uses it (same behavior as §9.5).

**`UsageMonitor`** (main actor, one per `PanelController`, for its selected session's agent): since M25 the per-source cache (`sources`) is `static`, shared by every pill, so two pills on one account never fetch twice; a finished fetch (a static `finished`, not tied to the monitor that asked, whose pill may be gone) publishes to every live monitor (`monitors`, a weak `NSHashTable`) showing that source.
- `harness` (set at init and by `switchAgent`), `enabled` (`config.showUsage`), `onChange: (UsageReport?, String?) -> Void` (report to show, or nil with a reason: nil reason = loading), `supports(harness)`.
- Per-source cache, keyed by harness and `executablePrefix(command)` (so Codex profiles with different `CODEX_HOME`s don't share numbers): last good report, `nextAllowed`, `inFlight`, last failure reason. Switching back to a harness shows its cached report at once if not stale.
- `refresh(_:command:)`: for the current agent, or (M24) for `command`, another session's agent whose turn just ended, cached for when that session is shown. Nothing if disabled, unsupported, in flight, or before `nextAllowed`. `setCommand` does nothing for the current command (switching between two Claude sessions doesn't refetch); selecting a session calls it and `setAgentModel` with that session's model. `.poll` (a 60 s `Timer` in `.common` modes) fetches only if there's no report, it's stale, or it's ≥ 5 min old; `.event` (expand, agent switch, a turn ending = status `.done`, turning Show Usage on) fetches regardless of age. After a success `nextAllowed` = now + 2 min (Claude; its `/usage` hits a rate-limited endpoint) / 1 min (Codex, Antigravity); after `signedOut` (Antigravity) 1 min; after `unavailable` (e.g. Claude with an API-key login or signed out) 10 min; after `noAnswer` (Antigravity) never, until Show Usage is toggled; after another failure, 5 min. (M15–M20 also had a 429 backoff and `keychainDenied` for the old Claude source; removed in M21.) Failures keep showing the last report until it goes stale; with none, the reason is shown.
- Every timer tick also re-publishes (so countdowns and staleness update each minute). Results for a harness that's no longer current update the cache only. Logs `usage: <harness> 5h 12% 7d 47%` or `usage: <harness> failed: <reason>` (never the token).

### 9.8 Working directory (M16)
The agent's working directory is `config.cwd` (§8.1). `PanelController` keeps it as `workingDirectory` (absolute, `Config.normalize`d: `standardizedFileURL.path`, so `/private/tmp` and `/tmp`, or `a/../b`, are one directory) and `recentDirectories` (absolute, newest first, at most 8, saved in `state.json`).

**`openDirectory(_ path:show:)`** (the menu and the picker) is `apply(LaunchRequest(directory: path, show: show))` (§9.9): a nonexistent directory is logged and ignored; otherwise it moves to the front of the recents (state saved), and if it differs from `workingDirectory` the agent is restarted there (`changeAgent(command:directory:)`: sets `workingDirectory`, `config.cwd = Config.abbreviate(path)`, the header title and path, saves `cwd`, and calls `session.switchTo(command:directory:)`, one `restart()`, no conversation carried over). The same directory never restarts the agent. Then, if `show` and not animating: collapsed → `expand()` (focused); expanded → make key and focus the terminal. Agent switches (§9.5) go through `changeAgent` too.

**Menu** (`makeDirectoryMenu()`): the current directory, then the recents (skipping ones that no longer exist), up to 8, each titled with its `~`-abbreviated path and the folder's Finder icon (16 pt); the current one is checked. Picking one calls `openDirectory(path, show: false)`. Then a separator and **"Choose Folder…"**: an `NSOpenPanel` (directories only, can create folders, prompt "Open", starting in the current directory, `level = .statusBar + 1`, `collectionBehavior` plus `.moveToActiveSpace` and `.fullScreenAuxiliary` so it opens over a fullscreen app's Space). This is the **one place Poppy activates itself** (a picker can't take keyboard input otherwise): it remembers `NSWorkspace.frontmostApplication`, calls `NSApp.activate()`, runs the picker non-modally (`begin`), and when it closes yields activation back to that app and activates it; on OK, `openDirectory(url.path, show: true)`.

Folders opened with Poppy some other way (`open -a Poppy <dir>`, Finder's Open With, another app) are **ignored** and logged (review fix): any app could otherwise silently restart the agent in a folder of its choosing, whose project config (hooks, plugins) the agent would load. Only the `poppy` command's request files are accepted (§9.9), and Info.plist declares no document types (an earlier M16 draft declared `public.folder`; `open -a` delivers the request files without it, verified).

When the directory changes, the one being left is also kept in the recents (review fix), so the directory Poppy launched in can be picked again.

### 9.9 The `poppy` shell command (M16)
`poppy [options] [directory]` in a terminal opens Poppy on a session in that directory (default: the shell's current directory), launching it if needed: since M25 the first session already there, else a new one (it never restarts a running agent; M16–M24 restarted the one agent there). `scripts/install.sh` (§12) installs it as a small wrapper script, `$BIN_DIR/poppy` (default `~/.local/bin`), with the installed app's path baked in:
```sh
#!/bin/sh
exec "${POPPY_APP:-/Applications/Poppy.app}/Contents/MacOS/poppy" --cli "$@"
```
(In M16 it was a `poppy()` function in the developer's `~/.zshrc` pointing at `~/Documents/poppy/build/Poppy.app`; a shell function takes precedence over the script, and the installer warns if it finds one.)
**Client** (`CommandLineClient`, `nonisolated`): `main.swift` checks for `--cli` before creating `NSApplication` and, if present, runs `CommandLineClient.run(<the arguments after it>)` and `exit`s with its status; no app, window or menu bar item. It:
1. Parses the options (help text in `CommandLineClient.usage`): `-a/--agent NAME` (a built-in agent by name or command word, `claude`, `codex`, `agy`, `opencode`, or a `config.json` agent by name, case-insensitive; unknown → error listing the names), `-c/--command CMD` (any command), `--pill small|medium|large`, `--auto-open input|done|both|off` (sets both flags), `--focus`/`--no-focus`, `--usage`/`--no-usage`, `-b/--background` (don't expand), `--new` and `--new-pill` (M25), `-h/--help`, and at most one directory (relative to the shell's cwd; must exist). Errors go to stderr as `poppy: …` plus a hint, exit 2. `Config.load(quiet: true)` reads `agents` without writing defaults or logging.
2. Requires running inside the bundle (`Bundle.main.bundleURL` ends in `.app`; `swift run` isn't registered with LaunchServices).
3. Writes the `LaunchRequest` as JSON to `~/.config/poppy/run/request-<UUID>.json` (directory 0700, file 0600).
4. Runs `/usr/bin/open -g -a <this bundle> <file>` (`-g`: Poppy isn't brought forward; launched if not running).
5. Waits up to 5 s for Poppy to delete the file (it does when it reads it); if it's still there, **withdraws** it (deletes it, so it can't take effect later, after the user has moved on; review fix), says `poppy: Poppy didn't pick up the request within 5 s; nothing was changed. Try again.` and exits 1. (In testing, one request right after rebuilding wasn't picked up and couldn't be reproduced; this makes such a case visible and harmless.)

**Why a file, not a `poppy://` URL:** a registered URL scheme could be opened by any web page, and a request can carry a command to run. A request file in the user's own `~/.config/poppy/run/` can only come from something that can already write Poppy's config (and so set `command` anyway).

**`LaunchRequest`** (`nonisolated struct`, Codable): `directory`, `command`, `pillDiameter`, `autoOpenOnInput`, `autoOpenOnDone`, `autoOpenFocus`, `showUsage` (all optional: nil = leave as is), `show` (default true), `new: Bool?`, `newPill: Bool?` (M25). The app accepts a request file only if it's directly in `run/` (compared with symlinks resolved on both sides, for a symlinked `~/.config`; review fix), named `request-*.json` (`isRequestFile`); `consume` reads and deletes it (an invalid one is logged and deleted). At launch, request files older than 5 min are deleted.

**App side:**
- `AppDelegate.application(_:open:)`: each request file is consumed; anything else is ignored and logged (§9.8). Logs `open request: <dir>[, agent <command>]`. If the controller exists, `controller.apply(request)`; otherwise (the open event arrives before `applicationDidFinishLaunching` when it launched Poppy, verified) it's appended to `pendingRequests`: launch then sets `config.command` and `config.cwd` from them (§4) before creating the session, so the agent starts once, in the right place, and then `apply`s each in order.
- **`PillManager.apply(_:)`** (M25; `PanelController.apply` M16–M24, which now only serves the menu's folder changes, §9.8): settings first, each through the same code as the settings page and saved the same way (`setPillDiameter`, only for a preset diameter whoever wrote the request (review fix), `setAutoOpen(key, value)`, `setShowUsage`); the directory (validated, added to the recents; invalid → the default folder, logged); a requested command is saved as `command` (the default for new sessions). Then, logged `poppy: …`:
  - `newPill` → a new pill with one session there (expanded unless `-b`).
  - otherwise, unless `new`: the first session in that folder (normalized) and, with `-a`/`-c`, running that command, looking in the most recent pill first, then the others in order → `reveal(_:show:)`: selected, and its pill opened and focused. With `-b` it's only selected, and not while the user is typing in that pill.
  - otherwise a new session in the most recent pill (`addSession`): selected and shown; with `-b` only added, selected unless the user is typing in that pill. With no pill, a new pill.
  - Known edge: `--new-pill` that launches Poppy with no saved layout gives two pills (the default one, started from the request's folder, and the requested one).

### 9.10 Images and files into the agent (M17)
Agents take an attachment as a **path**: Claude Code and Codex attach an image when its path is pasted (a terminal drop is exactly that). So Poppy turns every image or file into shell-escaped paths and pastes them into the agent (`PoppyTerminalView.pasteText`: `send(txt:)`, wrapped in `ESC[200~`/`ESC[201~` when `terminal.bracketedPasteMode`, so the agent sees one paste). SwiftTerm's own paste only reads text and it accepts no drops.

**`Attachments`** (`Terminal/Attachments.swift`):
- Images are saved as PNG in `<NSTemporaryDirectory>/poppy-images/` (0700; per-user and private), named `image-<yyyyMMdd-HHmmss>.png` (with `-2`, `-3`, … if taken): PNG data as is, TIFF converted. Promised files are received into their own `drop-<UUID>/` folder per drop (names can't collide). Entries created over 7 days ago (creation date: a promised file keeps its original modification date) are deleted at launch and on every agent (re)start.
- `text(from:completion:)` (true if it handled it): file URLs → their paths; else file promises (`NSFilePromiseReceiver`, e.g. Mail, Photos; the screenshot thumbnail also offers a file URL, which wins) → received as above, then their paths (asynchronously; failures logged; the reply handler is built in a `nonisolated` helper, since AppKit calls it on the operation queue and a main-actor closure would trap there); else PNG/TIFF data **with no non-blank text** → saved, then its path (text wins, as for ⌘V, e.g. a dragged rich-text selection). `completion` runs on the main actor.
- `pasteText(for:)`: file reference URLs are turned into path URLs (`filePathURL`); a path containing a control character (e.g. a newline in a file name) is left out and logged; the rest are joined by spaces, each with a backslash before shell-special characters (as Terminal does for a drop), plus a trailing space.
- `hasAttachment(_:)` (for ⌘V): file URLs, or image data with no non-blank text; so copied text (even with an image alongside) still pastes as text.
- **`sanitized(_:)`** (every Poppy-originated paste goes through it, in `pasteText`; review fix): CRLF/CR → LF, then every C0/C1 control character and DEL is removed except tab and newline. So no pasted text (a dropped string, a promised file's name) can contain `ESC[201~` and end a bracketed paste early, turning the rest into keystrokes (e.g. submitting a prompt or answering a permission dialog). Tested: `hello ESC[201~ CR rm -rf ~` becomes harmless text.

**Ways in:**
- **⌘V** (`PoppyTerminalView.paste`): attachments if `hasAttachment`, else SwiftTerm's text paste. So a screenshot copied with ⌘⌃⇧4, "Copy Image" from a browser, or files copied in Finder paste as paths. (Ctrl+V still goes to the agent, e.g. Claude's own clipboard-image paste.)
- **Drop on the terminal** (`registerForDraggedTypes(Attachments.dropTypes)`: file URL, PNG, TIFF, string, and file-promise types; registered on each new terminal view): attachments, else a dropped string is pasted (sanitized). The operation is below.
- **Operation:** `Attachments.operation(for:)`: `.copy` if the source allows it, else the first of `.generic`, `.link`, `.move` it allows. Each drop logs `drop: on pill|terminal ops=<mask> types=[…]`, then `attachments: …` (files, promised files, or nothing found).
- **Drop on the pill** (`PillView`, same types; accepted only if there's a session and not animating). The logo `NSImageView` is `unregisterDraggedTypes()`'d: an image view registers for image drags itself, so it took the drag over the middle of the pill and refused it (found in the user's M17 test: drops only worked when the drag entered across the rim). `PanelController.dropped(_:)` pastes the same way, then `sendToAgent` expands the panel (focused) or focuses it. **Not while the agent is waiting for an answer** (status `.waiting`, §9.6): then nothing is pasted (logged) and the panel is only shown, since the pasted characters could answer its prompt (review fix).

### 9.11 Antigravity CLI (M19)
Google retired the standalone Gemini CLI for personal accounts on 2026-06-18 (it still works for Gemini Code Assist Standard/Enterprise and paid API keys) in favor of the **Antigravity CLI**, command `agy` (installed by `curl -fsSL https://antigravity.google/cli/install.sh | bash` into `~/.local/bin`). Poppy adds it as a built-in agent. (It was first added beside Gemini CLI; Gemini CLI support was then removed at the user's request.)

**Measured with `agy` 1.2.14 (2026-09-30, scratch folder, `agy -p … --dangerously-skip-permissions`, probe hooks logging to a file):**
- Hook events are only `PreInvocation` (before each model call), `PreToolUse`, `PostToolUse`, `PostInvocation` and `Stop` (docs: antigravity.google/docs/hooks). Order seen for one prompt with one tool call: PreInvocation → PreToolUse → PostToolUse → PostInvocation → PreInvocation → PostInvocation → Stop (`"fullyIdle":true`, `"terminationReason":"NO_TOOL_CALL"`).
- A hook `command` is run **through a shell**: an inline `echo … >> file` snippet ran, and a script path followed by an argument got the argument.
- Hooks **inherit the agent's environment** (a variable set on `agy` was visible in every hook).
- A hook that prints **nothing** (and exits 0) is fine for every event, `PreToolUse` included: the tool call went ahead.
- A plugin **directory** placed in `~/.gemini/config/plugins/<name>/` (with `plugin.json` and `hooks.json`) is picked up with no install step. One placed in `~/.gemini/antigravity-cli/plugins/<name>/` (the CLI's own install staging folder) is **not** (it needs `agy plugin install`). `agy plugin validate <dir>` accepted the probe plugin ("hooks: 1 processed"). The probe's `plugin.json` had the same fields as Poppy's (`$schema`, `name` equal to the folder name, `description`).
- `hooks.json` format (both worked): a top-level object of named hooks, each `{ "<Event>": [handlers] }`. For `PreInvocation`, `PostInvocation` and `Stop` a handler is `{"type": "command", "command": "…"}` (optional `"timeout"` seconds, default 30). For `PreToolUse`/`PostToolUse` it's `{"matcher": "*", "hooks": [{"type": "command", "command": "…"}]}`.
- No event exists for "waiting for the user" (a permission prompt) or for session start.
- **Interactive TUI** (driven through a pty, permissions **not** skipped, the hooks in a plugin in `~/.gemini/config/plugins/`): the plugin's hooks fire with no approval prompt for them. For one prompt with one shell command: PreInvocation → PreToolUse → *(the TUI shows "Requesting permission … Run this command?")* → PostToolUse (after approval) → PostInvocation → PreInvocation → PostInvocation → Stop. **`PreToolUse` fires before the permission prompt.** Nothing fired during 40 s idle after `Stop` (no background model calls). New folders first show a "Do you trust the contents of this project?" prompt; no hooks fire before it's answered.
- `agy` does **not** run Gemini CLI's hooks in `~/.gemini/settings.json` (a Gemini-format hook added there temporarily never fired; the file was restored), so Gemini entries Poppy wrote there before Gemini CLI support was removed never report for `agy`.

**Agent entry.**
- `Harness` gains `.antigravity`, recognized from the command word `agy` only (not `antigravity`, which is likely the Antigravity IDE's launcher; `poppy -a antigravity` still works through the profile name). `displayName` "Antigravity". `HarnessLogo.fileName(for:)` (the existing private mapping) gets `.antigravity` → `"antigravity"`.
- `AgentCatalog.builtIns`: Claude Code (`claude`), Codex (`codex`), **Antigravity (`agy`)**, opencode (`opencode`). `poppy -a agy` and `-a antigravity` both work through the existing name-or-command match (`agentCommand` compares lowercased names and commands); the `--agent` help line in `CommandLineClient.usage` lists `claude, codex, agy, opencode`.
- Logo: `Resources/Logos/src/antigravity.svg`, the lobe-icons Antigravity mono mark (`viewBox="0 0 24 24"`, one path, `fill-rule="evenodd"`, no packed arc flags), rendered to `antigravity.png` by `scripts/render-logos.swift` (re-rendering left the other PNGs byte-identical). `bundle.sh` copies `Logos/*.png` by glob, so nothing else changes.
- Usage meters: added in M20 (§9.12).

**Status hooks** (`StatusHooks.prepare`, `case .antigravity`): a Poppy-owned plugin, like opencode's, so no user file is ever edited.
- Directory: `~/.gemini/config/plugins/poppy-status/` (`NSHomeDirectory()`; no environment override is known for `~/.gemini`).
- `plugin.json`: `{"$schema": "https://antigravity.google/schemas/v1/plugin.json", "name": "poppy-status", "description": "Reports agent status to Poppy; does nothing outside Poppy."}`.
- `hooks.json` (exactly this shape; no wrapping key, no `timeout`, so the default 30 s applies):
  ```json
  {"poppy-status": {
    "PreInvocation": [{"type": "command", "command": "<StatusHooks.command(.working)>"}],
    "PreToolUse":  [{"matcher": "*", "hooks": [{"type": "command", "command": "<StatusHooks.command(.working)>"}]}],
    "PostToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "<StatusHooks.command(.working)>"}]}],
    "Stop": [{"type": "command", "command": "<StatusHooks.command(.done)>"}]
  }}
  ```
  That is: one named hook `"poppy-status"` with `PreInvocation` → working, `PreToolUse` (matcher `"*"`) → working, `PostToolUse` (matcher `"*"`) → working, `Stop` → done, each a single handler whose command is `StatusHooks.command(status)` (the same shell snippet as every other agent, §9.6: a no-op without `POPPY_STATUS_FILE`). No `idle` (a new start already sets idle) and no `waiting` (no event for it; the user chose to leave it out rather than guess from a stalled tool call). So the pill is never orange for Antigravity and Auto-Open "when input is needed" never fires for it; "when done" does. And since `PreToolUse` fires before a permission prompt, the pill is **blue (working) while `agy` waits for the user to approve a command**. `PostInvocation` isn't used: every model call is followed by more work or by `Stop`, so working-until-`Stop` is enough.
- Both files are generated with `JSONSerialization.data(withJSONObject:options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])`, decoded as UTF-8 plus a trailing `\n` (if serialization throws, log `status hooks: …` and skip), and written through a shared `static func writeIfChanged(_ text: String, to url: URL)` (the opencode writer becomes a caller of it): skip if the file already has exactly that text; else create the directory (intermediate directories, so a missing `~/.gemini/config` is fine) and write atomically; log `status hooks: wrote <path>` or the failure. They are Poppy-owned **plain files**: a symlink whose target differs is replaced by a plain file (one whose target already matches is left alone), unlike the merged Codex/Gemini files. Pretty-print spacing can differ between macOS releases; that only causes one harmless rewrite.
- With `statusHooks` false the plugin isn't written, and one written earlier stays (inert, like the other agents' entries).
- `Stop` reports done even if `fullyIdle` were false (background subagents still running); not seen in testing. Accepted: reporting done a little early is better than never.
- `~/.gemini/config/` is shared with the Antigravity desktop app and IDE, so the plugin's hooks also run there, where they do nothing (no `POPPY_STATUS_FILE`). Disclosed in the README, with the plugin folder in the uninstall steps.
- **README** (part of M19): Antigravity in the intro's agent list and the requirements' example CLIs; the `-a` help block; a status-hooks bullet (the plugin folder, shared with the desktop app/IDE where it does nothing, no orange, blue during approval prompts); `~/.gemini/config/plugins/poppy-status` in the uninstall `rm`. §9.6's `prepare` doc comment and "Installing" list gain Antigravity, and its **Limitations** gain: an `agy -p` run from another agent inside Poppy (inherits `POPPY_STATUS_FILE`) can report `done` mid-turn, and so can the Antigravity IDE or desktop app if launched from Poppy's terminal. Nor is `agy`'s folder-trust prompt in a new folder reported (no hook fires before it), so the pill stays idle while `agy` waits on it.

### 9.12 Antigravity usage meter (M20)
The user asked for a usage meter for Antigravity, with the pill ring following the model in use (their choice over "whichever is lower" and "always Gemini").

**Measured with `agy` 1.2.14 (2026-09-30):**
- Antigravity's limits are **weekly, per model group**, with no 5-hour window: "Gemini Models" (Gemini Flash, Gemini Pro) and "Claude and GPT models" (Claude Opus, Claude Sonnet, GPT-OSS). `/usage` in the TUI shows "Weekly Limit Remaining" per group.
- `agy -p /usage --output-format json --print-timeout 20s` prints them without a model call (`"num_turns":0`, all token counts 0) in 2–4 s, from any folder (an untrusted temp folder and `~` both worked; no trust entry or files were created). One stdout line:
  ```json
  {"conversation_id":"","status":"SUCCESS","response":"…tab-separated text…","num_turns":0,"usage":{…},
   "command":{"name":"usage","data":{"description":"…","groups":[
     {"name":"Gemini Models","description":"Models within this group: Gemini Flash, Gemini Pro","buckets":[
       {"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"…","window":"weekly","remaining_fraction":0.9486280083656311,"reset_time":"2026-10-07T17:30:59Z"}]},
     {"name":"Claude and GPT models","description":"Models within this group: Claude Opus, Claude Sonnet, GPT-OSS","buckets":[
       {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"2026-10-07T18:06:08Z"}]}]}}}
  ```
  Through the login shell the user's dotfiles may print other lines first (here "export plugin already enabled"), so the JSON line has to be picked out.
- Every hook's stdin JSON has `"modelName"` (e.g. `"gemini-3.8-flash-high"`, `"claude-sonnet-4-6"`; `agy models` lists the ids: `gemini-…`, `claude-…`, `gpt-oss-…`). The stdin is one line and is closed after writing: a `PreInvocation` hook doing `grep -o '"modelName":"[^"]*"' | head -n 1 | cut -d '"' -f 4` finished in well under a second and got `claude-sonnet-4-6` for `agy -p … --model claude-sonnet-4-6`. The current model is not stored in `agy`'s settings, so the hook is the only source.

- Run while an interactive `agy` was mid-turn on the same account (with `--dangerously-skip-permissions`, a `sleep 8` tool call), `agy -p /usage` succeeded in 2.5 s and the interactive session went on to `done`; a later `/usage` still worked. In the interactive TUI the model-recording hook below (with its Poppy check first) got stdin closed too: it finished within the same second and wrote `gemini-3.8-flash-high`.
- **Signed-out `agy -p` opens the Google sign-in page in the browser** (seen in this session: a signed-out background `agy -p` run brought up the sign-in page). So Poppy must never run it signed out.
- `agy`'s login is a Keychain item with service `gemini`, account `antigravity` (created at the moment of sign-in; the docs say `/logout` purges the tokens). `security find-generic-password -s gemini -a antigravity` **without** `-w`/`-g` exits 0 when it exists and 44 when not, and reads only attributes, so there's no access prompt.

**Model** (`Usage/UsageSources.swift`):
- `UsageWindow` gains `name: String?` and `matchText: String?` (optional trailing `init` parameters defaulting to nil, so Claude/Codex call sites don't change). `label(fallback:)` returns `name` when set, else the length label as today.
- `UsageReport` gains `var ring: UsageWindow?` (default nil; set only by the monitor when publishing) and `func ringWindow(forModel model: String?) -> UsageWindow?`:
  - If neither present window has a `matchText` (Claude, Codex): `short`.
  - Otherwise (Antigravity) among the present windows (`short`, `long`; either may be nil after `current()` drops a reset window): with a model, `family` = the first word of the model id lowercased, split on non-alphanumerics (`gemini-3.8-flash-high` → `gemini`); a window **matches** if its `matchText`, split into words on non-alphanumerics, contains `family` as a whole word. If exactly one window matches, return it. Otherwise (no model yet, no match, or both match) return the window with the higher `usedPercent` (the group closest to running out; ties: `short`).
- The footer keeps the **fetched order** (Gemini first, then Claude/GPT), so its rows never jump; only the ring follows the model.

**Fetch** (`AntigravityUsage.fetch(command:) throws -> UsageReport`, `nonisolated enum`, run detached like Codex):
1. **Signed-in check first:** `ChildProcess.run(LaunchSpec(executable: "/usr/bin/security", args: ["find-generic-password", "-s", "gemini", "-a", "antigravity"], environment: [], currentDirectory: NSHomeDirectory()), label: "agy login check", timeout: 5)`. Exit status 0 → continue; anything else (44 = no item, or a failure) → throw `UsageError.signedOut`. `agy` is not run.
2. `ShellEnvironment.probeSpec(script: StatusHooks.executablePrefix(command) + " -p /usage --output-format json --print-timeout 20s")`, `ChildProcess.run(spec, label: "agy usage", timeout: 25, until: { response(in: $0) != nil })`.
3. `response(in:)`: the first stdout line that parses as a JSON object whose `command.name` is `"usage"`. None → `UsageError.noAnswer` ("no answer from agy (turn Show Usage off and on to retry)"), handled like `keychainDenied` (`nextAllowed = .distantFuture` until Show Usage is toggled): an expired or revoked login (Keychain item still present) could make `agy -p` wait on a browser sign-in, which must not repeat (code review). `status` other than `"SUCCESS"` → `failed(<first line of response, trimmed, at most 120 characters>)`, or `failed("agy: <status>")` if `response` is empty.
4. Groups: `command.data.groups`, in order. A group needs a `name` and at least one bucket with a numeric `remaining_fraction`; otherwise it's skipped. From the bucket with the lowest `remaining_fraction`: `UsageWindow(usedPercent: (1 − remaining_fraction) × 100, resetsAt: reset_time parsed with `ISO8601DateFormatter()` and, if that fails, again with `[.withInternetDateTime, .withFractionalSeconds]` (nil if missing or unparsable; the window is kept), minutes: `window` "weekly" → 10080, "daily" → 1440, else nil, name: shortName(group name), matchText: (name + " " + description).lowercased())`.
5. `shortName`: drop a trailing " models" (any case), then replace " and " with "/": "Gemini Models" → "Gemini", "Claude and GPT models" → "Claude/GPT".
6. `short` = the first kept group, `long` = the second (more are ignored); none → `failed("no usage in response")`.
- `UsageError.signedOut` (`description`: "Antigravity isn't signed in (sign in to agy; usage updates within a minute)"): **not** like `noAnswer`: the check never prompts and never runs `agy`, so it's retried after 60 s (goldfish round 2: blocking it for good would stick on a first run, where `agy` starts, the fetch fails, and the user then signs in inside the TUI; Restart Agent doesn't call `setCommand`).

**Monitor** (`UsageMonitor`):
- `supports` includes `.antigravity`; `refresh` dispatches by harness (Claude async until M21, §9.13; Codex and Antigravity detached); after a success `nextAllowed` = now + 60 s for Antigravity (the existing non-Claude value); after `signedOut`, also now + 60 s (not the 5-minute failure retry).
- `private var agentModel: String?` and `func setAgentModel(_ model: String?)`: store it and `publish()` if it changed. `setCommand` clears it.
- `publish()`: `if var report = source?.report?.current() { report.ring = report.ringWindow(forModel: agentModel); onChange?(report, nil) }`; the other branches are unchanged.
- `PanelController.usageChanged` passes `report?.ring` to `pillView.setUsage` (instead of `report?.short`); the footer gets the report as before.

**Recording the model** (`StatusHooks`, `TerminalSession`):
- The Antigravity plugin's `PreInvocation` handler (§9.11) becomes `{"type": "command", "command": StatusHooks.antigravityInvocationCommand, "timeout": 5}`, where `static let antigravityInvocationCommand` is the raw string `#"[ -f "$POPPY_STATUS_FILE" ] || exit 0; printf %s working > "$POPPY_STATUS_FILE"; m=$(grep -o '"modelName":"[^"]*"' | head -n 1 | cut -d '"' -f 4); [ -n "$m" ] && printf %s "$m" > "$POPPY_STATUS_FILE.model"; exit 0"#` (status first, so it's never delayed by the stdin read; the model poll is independent of the status poll). It checks for Poppy **before** reading stdin, so in the Antigravity IDE/desktop app (which share the plugin folder) it still exits at once without reading anything; the 5 s timeout bounds a host that never closes stdin. `writeIfChanged` rewrites the plugin's `hooks.json` on the next `agy` start.
- `TerminalSession`: `private(set) var agentModel: String?`, `var onModelChange: ((String?) -> Void)?`, `private var lastModelDate: Date?`. The model file is `statusFile` + `.model`. `pollStatus()` first runs `pollModel()` (independent of the status file's guard): if the model file's modification date differs from `lastModelDate`, read it and trim; if non-empty, set `lastModelDate`, and if it differs from `agentModel`, set it, log `status: model <id>` and call `onModelChange`. An empty read (mid-write) leaves `lastModelDate` alone so it's read again. `newStatusFile()` sets `agentModel = nil` (calling `onModelChange(nil)` if it was set) and clears `lastModelDate`; `removeStatusFile()` also removes the model file. Stale-file cleanup already covers it (`status-<pid>-<gen>.model` starts with `status-` and splits into three parts on `-`). A hook that passed its check just before Poppy removed the files can recreate an orphan `.model` file; it's removed by the next launch's cleanup (accepted).
- `PanelController.init`: `session.onModelChange = { [weak self] in self?.usage.setAgentModel($0) }`, next to `onStatusChange`.

**Display:** the footer shows "Gemini" then "Claude/GPT" (the `name`s), each with "% left · resets in 6d 23h" as usual. The ring shows the model's group (or the one closer to running out). The pill's tooltip/accessibility label says "· 12% of the Gemini weekly limit used" when the window has a `name`: `"of the \(name)\(period) limit used"` with `period` " weekly" for `minutes` 10080, " daily" for 1440, else empty; without a `name`, the existing "of 5h used". Switching the model inside `agy` (`/model`) moves the ring on its next model call.

**Limits:** a nested `agy` run inside Poppy (§9.6 limitations) can also write the model file.

### 9.13 Claude usage from `claude -p /usage` (M21)
The user chose to replace the Claude meter's source (the Keychain token + `api.anthropic.com/api/oauth/usage`, §9.7) with Claude Code's own `/usage` command, like Codex and Antigravity, with **no fallback** to the old way.

**Measured with Claude Code 2.1.285 (2026-09-30):**
- `claude -p "/usage" --output-format json --no-session-persistence` runs `/usage` as a local command: no model call (`"num_turns":0`, `"total_cost_usd":0`), ≈ 0.3 s inside Claude Code, ≈ 3.5 s including the login shell. Output is one JSON line: `{"type":"result","subtype":"success","is_error":false,"local_command":"usage","result":"<text>",…}`.
- Without `--no-session-persistence` every run saves a session transcript (it would show in `claude --resume`); with it, nothing is saved (only an empty `~/.claude/projects/<cwd>/memory/` folder appears, which for Poppy's home-folder runs already exists). Each run also triggers Claude Code's plugin/skill sync (small files under `~/.claude/plugins`, `~/.claude/skills`).
- The `result` text starts "You are currently using your subscription to power your Claude Code usage" (or "…your overages…"), a blank line, then one line per limit, then a "What's contributing to your limits usage?" section. The limit lines, from the code in the binary (function building them): for each of `Current session` (`rate_limits.five_hour`), `Current week (all models)` (`seven_day`), `Current week (Sonnet only)` (`seven_day_sonnet`, Max/Team plans only) and `Current week (<display_name>)` (model-scoped), skipping missing ones: `"<title>: <floor(utilization)>% used"` plus, if there's a reset time, `" · resets <time> (<IANA time zone>)"` (the separator is U+00B7). The time is always a date: `toLocaleString("en-US", {month: "short", day: "numeric", hour: "numeric", minute: <omitted when :00>, hour12: true}, plus year when not the current year)` with AM/PM lowercased, e.g. `Sep 30 at 2:59pm`, `Oct 2 at 5:59am`, `Sep 30 at 3pm` (seen), `Jan 3, 2027 at 6am`.
- **The user's own hooks fire for these runs** unless user settings are skipped: this machine's `~/.claude/settings.json` has SessionStart/SessionEnd hooks (Superset, Xirp), and `--debug hooks` showed Superset's SessionEnd hook running for a plain `claude -p /usage`. With `--setting-sources project`, run from a folder with no `.claude/` (a temp folder), no settings hooks ran (only Claude Code's built-in telemetry module) and `/usage` still answered (login comes from the Keychain, not settings). `--bare` is no use: it skips hooks but also the OAuth login. From home, `project` settings would be `~/.claude/settings.json` itself, so the run must not use `~` as its folder.
- The Keychain is no longer read by Poppy, so there's no "Always Allow" prompt; Claude Code refreshes its own login.

**Fetch** (`ClaudeUsage.fetch(command:) throws -> UsageReport`, `nonisolated`, now synchronous and run detached like Codex/Antigravity; replaces the async Keychain + URLSession version):
- `var spec = ShellEnvironment.probeSpec(script: "cd '<temp, single-quote escaped>' && " + StatusHooks.executablePrefix(command) + " -p /usage --output-format json --no-session-persistence --setting-sources project")` (the `cd` because `-l -i` dotfiles may change folder), then `spec.currentDirectory = FileManager.default.temporaryDirectory.path` (a per-user folder with no `.claude/`, so no settings hooks run; its empty `~/.claude/projects/<temp>/memory/` folder is created once), then `ChildProcess.run(spec, label: "claude usage", timeout: 20, until: { result(in: $0) != nil })`. Skipping user settings also skips any `env`/`apiKeyHelper` there; that's accepted (the login is the Keychain one Claude Code uses interactively). (The prefix is the running command's, so a `CLAUDE_CONFIG_DIR=…` assignment applies, and the cache key already includes it.)
- `result(in:)`: the first stdout line that parses as a JSON object with `"type": "result"` (so an error before the local command runs is still seen). None → `UsageError.failed("no answer from claude")`. `is_error` true → `failed(<first line of result, trimmed, ≤ 120 chars>)`.
- Lines of `result` matched with `^(Current session|Current week \(all models\)): (\d+)% used(?:.*? · resets (.+))?` (the `·` written as `\u{00B7}` in the Swift literal; after trimming each line; Claude Code 2.1.358 (seen 2026-12-27) puts the elapsed time in between, `4% used · 16m of 5h · resets …` and `3% used · day 3 of 7 · resets …`, so anything between "used" and "resets" is skipped): `Current session` → `short` (minutes 300), `Current week (all models)` → `long` (minutes 10080); other titles are ignored (as before: only the 5-hour and all-models weekly windows). `usedPercent` = the number.
- Neither line found: Claude Code's `/usage` code (read from the binary) prints the "You are currently using your subscription…" / "…your overages…" header **only** for a subscription login; otherwise (API key, signed out, a gateway) it prints just a cost summary. So: text starting "You are currently using your" → `failed("couldn't read Claude's /usage (Claude Code may have changed its wording)")`, retried after 5 min (a wording change; nothing wrong is shown); otherwise `UsageError.unavailable("no subscription limits reported (not signed in, or an API-key login)")`, retried after 10 min (so a sign-in shows up reasonably soon).
- **Reset time** (`resetsAt`, nil if it can't be parsed; the window is still shown): take the text after "resets "; if it ends in `(<zone>)`, `TimeZone(identifier:)`, else `TimeZone(abbreviation:)`, else no date at all (reading it in the wrong zone would be silently wrong); without a suffix, the current zone. Remove any whitespace before a trailing am/pm (ICU may use U+202F or U+00A0) and uppercase just that am/pm (uppercasing everything would break the literal `'at'`; caught by the test). Parse with a `DateFormatter` (`en_US_POSIX`, that zone, `defaultDate` = Jan 1 of the current year in that zone) trying, in order: `MMM d, yyyy 'at' h:mma`, `MMM d, yyyy 'at' ha`, `MMM d 'at' h:mma`, `MMM d 'at' ha`, and the same four with `, ` instead of ` 'at' ` (other ICU versions print "Sep 30, 2:59 PM"). Without a year, a date more than 30 days in the past moves to next year (a reset is never far in the past). Tested: `Sep 30 at 2:59pm`, `Oct 2 at 6am`, `Jan 3, 2027 at 6am`, `Sep 30, 2:59\u202FPM`, a yearless `Jan 2` rolling to next year, and the live output (reset 3pm and Oct 2 6am Chicago).
- Removed: the Keychain read (`security … -w`), `~/.claude/.credentials.json` fallback, the URLSession request and its `anthropic-beta`/`User-Agent` headers, `UsageError.keychainDenied` and `.rateLimited` (only Claude produced them) and the monitor's 429 backoff (`initialBackoff`, `maxBackoff`, `backoff`); `setEnabled`'s "retry a refused Keychain read" loop now only retries `noAnswer` sources (Antigravity). A rate-limited `/usage` shows whatever Claude Code prints (as a failure, retried after 5 min).
- `UsageMonitor`: every source now runs on one detached path with a `switch` over the harness (`.opencode`/`.other` can't happen: `supports` excludes them); `nextAllowed` after a success stays 120 s for Claude (its `/usage` hits the same rate-limited endpoint).

**Docs:** README's "What Poppy touches" Claude line; §9.7's Claude block and monitor bullets; §9.12's `signedOut` comparison; §3's concurrency note; risk 17 marked superseded.

### 9.14 Act on Selection (M28)
The user asked for a hotkey that hands what they selected in any app to Claude Code, which works out what it is (a multiple-choice question, a field to fill in, a coding problem, or something to explain) and answers **in that app**, without Poppy's panel opening. One hotkey, chosen with the user: with text selected it reads the text; with nothing selected it shows the ⌘⇧4 crosshair for a region screenshot. Accessibility finds the controls and acts on them; there is no screenshot-and-click fallback (canvas UIs, remote desktops) in v1.

First built with a headless `claude -p` call (a JSON answer schema, a progress note by the pill, Esc to cancel, Claude or Codex). The user then asked for a Claude Code **session in the pill** instead, so the status hooks' colors (§9.6) show progress and an explanation can be read in the panel; that replaced it.

**Hotkey:** `config.actHotkey`, none by default (in both Poppy and Poppy Dev), recorded in Settings › Act on Selection like the panel hotkey (§11.2). Each `GlobalHotKey` has its own Carbon id (1 the panel, 2 Act on Selection, 3 Send Selection §9.17) and its handler passes on events with another id, so all are registered at once. `HotKeyManager` takes the id, its config key and its fallback spec.

**Flow** (`ActController.hotkeyPressed`; ignored while a capture is still being read):
1. `AXIsProcessTrustedWithOptions(prompt: true)`; without it, nothing happens (logged; macOS shows its own prompt the first time). Poppy Dev needs its own grant.
2. The front app (`NSWorkspace.frontmostApplication`; Poppy itself is refused, logged).
3. **Capture** (`SelectionCapture.capture`, detached; messaging timeout 1.5 s):
   - Sets `AXManualAccessibility` on the app (Chromium and Electron builds that support it build their tree only when asked; others refuse it with -25205, harmlessly, and it's logged). Firefox-based browsers (Zen) and Chrome 2026 (tested) refuse it and keep their page tree off until an assistive app shows up. So when the first walk found no page content (nothing under an `AXWebArea`) and the switch was refused, Poppy sets `AXEnhancedUserInterface` (what VoiceOver sets; Zen builds its tree on it) and sets it back to false after the capture (it can slow other apps' window animations). Chrome refuses that too but builds its tree by itself a moment after an Accessibility client shows up. So while no page content has appeared, it walks again after 0.5 s and 0.8 s, stopping as soon as a walk finds no more elements than the one before (a native app: about 0.5 s more). Logs `act: window walked, <n> elements, <m> controls`.
   - **Selection:** `AXSelectedText` of the focused element; if empty, ⌘C (static text in a web page has no `AXSelectedText`): after the hotkey's modifiers are up (`KeyInput.waitForModifiersUp`, ≤ 1.5 s), post ⌘C, wait ≤ 0.6 s for `changeCount` to move, read the string, put the clipboard back (`ClipboardSnapshot`: every item's every type). No change = nothing selected. Cut to 20 000 characters.
   - **Controls:** a walk of the focused (else main) window, ≤ 6000 nodes, depth ≤ 80, one `AXUIElementCopyMultipleAttributeValues` per node (one attribute at a time where that call fails). The window's own close, minimize, zoom and full-screen buttons (by subrole) are skipped. Kept: text field, text area, combo box (text), checkbox (switch for the `AXSwitch` subrole), radio button, button, pop-up button, menu button, link, with a non-empty frame. A control's children aren't walked (except text controls and combo boxes). Label: title, description, the title element's value/title, placeholder, help, else the text of its children (≤ depth 4, 12 children), ≤ 160 characters. Value: text (≤ 300 characters, ≤ 4000 for the focused one), checked/unchecked, a pop-up's title. Anything under an `AXWebArea` is marked `inWeb`.
   - A link with the same label as an earlier one is dropped (a calendar repeats an event's link in every cell). Over 250 controls, the 250 nearest the mouse (the user just selected there) are kept. Sorted in reading order, ids `e1`, `e2`, ….
4. **Screenshot** when the selection is blank: needs Screen Recording (`CGPreflightScreenCaptureAccess`; else `CGRequestScreenCaptureAccess`, logged). `/usr/sbin/screencapture -i -x -o <poppy-images>/act-<stamp>.png` (the same folder and cleanup as §9.10); no file = cancelled, nothing else happens.
5. **Session** (`startSession`): the capture is kept under a random 8-character id (the last 20). The first message (`ActPrompt.text`) goes in `<poppy-images>/act-<id>.txt`: the app and window title, the selection (or "read the screenshot at <path>"), the controls one per line (`e7 text field (focused): "Answer" = empty`), how to act (below), and rules: decide between doing something in the app and explaining (explain in the session, don't touch the app); only listed ids; press only the checkboxes that must change; complete code solutions keeping the given signature; never press submit/next/send/delete unless the selection asks; act at once without asking; end with one line saying what was done.
   - The command: `claude --add-dir <poppy-images> --allowedTools 'Bash(<poppy-act>:*),Read' -- "$(cat <prompt file>)"`, with Poppy's status hooks inserted after `claude` as for any session (§9.6). So `poppy-act` and reading the screenshot never stop for a permission question (checked: the rule matches, also with a heredoc).
   - `PillManager.startActSession` adds it to the most recent pill (a new pill if there's none) with `PanelController.addActSession`: named "<App> (act)", not shown, selected unless the user is busy in that panel. `TerminalSession(config:startCommand:)` runs that command the first time only; a restart and `command` are a plain `claude`. `isTransient`: it's left out of the saved layout (`savedSessions`; the saved selection is counted among those), so a relaunch never reruns it.
   - **Folder:** `<config dir>/act` (`~/.config/poppy/act`, empty). Claude Code asks once whether to trust a folder, and no hook reports that question (found in the first test: the session sat at it in `~` with the pill idle). Poppy reads `~/.claude.json`'s `projects[<folder>].hasTrustDialogAccepted` (only reads: Claude Code rewrites that file constantly); until it's true, the panel opens on the session so the question can be answered. After that the panel never opens.
6. **Acting: `poppy-act`.** `<config dir>/bin/poppy-act` (written by Poppy, rewritten only when it changes, 0755) is `exec '<Poppy's binary>' --act "$@"`: a client mode like `--cli` (§9.9), handled first in `main.swift`. `poppy-act <id> press e3 e5` or `poppy-act <id> text e7 [text]` (without text, stdin: the prompt shows a quoted heredoc; one trailing newline is dropped). `ActClient` writes `act-<UUID>.json` (`ActRequest`: capture id and actions) into the `run/` folder (0600; the same private folder and trust as §9.9's requests), hands it to the app with `open -g -a <bundle>`, waits up to 30 s for `<file>.reply` (`{ok, message}`), prints the message and exits 0, or 1 with it on stderr. `AppDelegate.application(_:open:)` gives `act-` files to `ActController.handle`, which looks up the capture ("unknown capture" after a relaunch), checks the app is still running, runs the actions (detached) and writes the reply atomically.
7. **Acting: `ActionRunner`** (0.12 s between actions). The app may be in the background (the user tested by clicking away; asked that it still work):
   - `press`: `AXPress`. Works in the background (Chrome, Zen, Safari, native; tested).
   - `enterText`: if `AXValue` is settable, set it and read it back for up to 1.5 s (browsers report it later: Chrome 0.1 s, Zen up to 0.9 s, measured), line endings aside. That works in the background in Chrome and Zen (the page gets its input events: the test page's echo) and native apps. Firefox-based apps (`isGecko`: the app ships `Contents/MacOS/XUL`) may keep reporting the old text of a text area in the background although the page has the new one, so for them an accepted set (`.success`) counts. Safari accepts a set value and ignores it (tested, foreground and background).
   - Otherwise pasting, which types into whatever is in front, so only if the captured app is in front; else the failure says "<App> has to be in front to type into "<label>"" and to ask the user to switch to it and run the command again. To paste: set `AXFocused` (then `AXPress` if that didn't focus it), and only once the control or a descendant has the focus, ⌘A and ⌘V of the text (after the hotkey's modifiers are up), with the clipboard put back after 0.4 s if nothing else changed it. Paste, not typed keys, so editors don't auto-indent or auto-close the code.
   - Failures come back to the session as the command's error.

**Finished sessions** (`config.actCleanup`, the user's request: "add options for these"): an act session that is done and was never looked at (`TerminalSession.wasSeen`, set wherever "done" is marked seen: the panel key on it) closes, without the close question:
- `next` (default, "When the next one starts"): `PillManager.startActSession` closes them first.
- `timer` ("5 minutes after it's done"): `ActController` checks every 30 s for ones `doneAt` 5 minutes ago or more.
- `keep` ("Never").
Working, waiting or opened sessions are never closed. Closing goes through `PanelController.closeFinished` → `removeSession` (the pill's last session takes the pill). The saved layout's selection (`savedSelection`) reads `selectedIndex` with a bounds check: a closing session saves the layout before the next one is selected (an index past the end crashed Poppy Dev in the test, through `session`).

**No note** (the user's choice): what stops Act on Selection before a session starts (no Accessibility or, with nothing selected, no Screen Recording permission, both of which macOS asks for the first time; Poppy in front; a prompt file that can't be written) is only logged. A note under the pill showed these until then; progress and answers were never shown there once sessions replaced `claude -p`.

**Settings** (a card before General): Act on Selection (a switch for `actEnabled`, M29: off, the hotkey's combo is kept but not registered, `HotKeyManager.setActive`, and the next two rows are dimmed), Hotkey, Close finished sessions (the three above), and Permissions ("Check Permissions…": the intro's permissions page alone, §9.15; M28 had buttons opening the two Privacy & Security panes).

### 9.15 Intro and setup (M29)
The user asked for a short guided flow at the first launch that explains Poppy and sets up what needs the user, checking each item's real state, every step skippable, and replayable from Settings. They then asked for it in the panel like Settings (not a window of its own), with Back and Next, and Act on Selection as a choice: its permissions page only when it's turned on.

**Where:** `IntroView` (`Views/IntroView.swift`) is a subview of `SettingsView`, shown in place of the settings' scroll view (`setIntroVisible`), so `settingsShown` is true while it shows and everything the page does applies (it takes the keyboard, Tab goes through the shown page's controls, `focusTarget`). It also covers the sidebar (the user's request): the settings page spans the panel's width, inset like the terminal, and the sidebar hides meanwhile (`ExpandedView.setSettingsCoversSidebar`). The header reads "Set Up Poppy" with **Skip** in Done's place (`HeaderView.setSettingsTitle`), or "Permissions" and Done for the page alone. A bar under the page (48 pt, aligned with the cards): Back (not on the first page), dots for the pages, Next (Done on the last one; the default button). Return is Next, Esc is Skip. The pages are built once and swapped as the scroll view's document; rows, cards and section headers are the settings page's (`SettingsView.row`, which gained an optional logo, `group`, `sectionHeader`).

**Pages:**
1. **Welcome:** the Poppy mark, "Welcome to Poppy", three short paragraphs (what it is; what else it does; that each step can be skipped and Settings › General › Show Intro… brings it back). Left-aligned: a centered wrapping label measured a line short.
2. **Your agent:** a row per built-in agent with its logo and "Checking…" / "Not installed." (with a "Get It…" button opening its page) / "Installed and signed in." / "Installed, not signed in yet: it asks you to when it starts." / "Installed.", and a "Use" radio for `command`. Use sets the default for new sessions; the selected session switches too if it runs the old default (`useAgent`). Installed comes from AgentCatalog's probe, re-run every 5 s while this page shows (`refreshIfNeeded(maxAge:)`). Signed in (`IntroChecks.isSignedIn`): Claude Code's `~/.claude.json` has `oauthAccount` or `primaryApiKey` (only read), Codex's `~/.codex/auth.json` or opencode's `~/.local/share/opencode/auth.json` exists, Antigravity's Keychain item exists (`AntigravityUsage.isSignedIn`, §9.12).
3. **Hotkeys:** Panel hotkey and, under an explanation of Act on Selection, "Use Act on Selection" and its hotkey; then the same for Send Selection (§9.17): more `HotkeyField`s on the same `HotKeyManager`s as the settings page.
4. **Permissions** (only with Act on Selection or Send Selection on): Accessibility (`AXIsProcessTrustedWithOptions`), Screen Recording (`CGPreflightScreenCaptureAccess`), each "Allowed" or "Not allowed" with a button: the first time "Allow…" asks macOS (`isTrusted(prompt: true)`, `CGRequestScreenCaptureAccess`, which also list Poppy in System Settings), after that "Open Settings" opens the pane (`PillManager.askForPermission`). Once Screen Recording was asked for and still reads not allowed, **Restart Poppy**: `/bin/sh -c 'sleep 1; open -a <bundle> --args --intro-permissions'`, then quit (the quit question still applies, §4). "Claude Code trusts the act folder": Trusted / Not yet / Needs Claude Code, from `ActController.isTrusted` (§9.14), explaining that the first act session opens the panel to ask.
5. **Finishing touches:** the `poppy` command (§9.9): the login shell's PATH (the probe shell, §9.5, printing `$PATH`, read in the background with Antigravity's login when the agent or this page shows, `IntroChecks.readSlow`) has an executable `poppy` → Ready; else `~/.local/bin/poppy` exists → Not on PATH, with the line for the shell's startup file (`~/.zshrc`, `~/.bash_profile`, fish's `fish_add_path`) and Copy; else Not installed ("Install puts it in ~/.local/bin.") with **Install** (for a downloaded Poppy, which has no install.sh): `CommandLineClient.installWrapper` writes install.sh's wrapper for this app (`Bundle.main.bundlePath` and executable, quoted for the shell's double quotes) to `~/.local/bin/poppy`, mode 755, never replacing an existing file; then the row reads Ready or Not on PATH. Options, as in Settings: Launch at login (with its note and Open Login Items, §4), Agent status, Open when the agent needs input / is done (dimmed without Agent status), Usage meters. Good to know: Desktop, Documents and Downloads prompts are expected (agents run as Poppy's children) and can't be asked for ahead of time.

**Live:** a 1 s timer re-reads every row while the panel is expanded (`refreshIntro`, also on becoming key, e.g. back from System Settings, and from `refreshSettings`, so a change anywhere shows at once). While the intro shows, a click outside never folds the panel (`foldsOnClickOutside`), so going to System Settings and back keeps it; collapsing otherwise (hotkey, menu) keeps the intro for the next expand, and an auto-open doesn't close it.

**Ending:** Skip, Esc, Done on the last page, ⌘, or anything that closes the settings page (`closeSettings` → `finishIntro`) saves `"introShown": true` (`PillManager.introFinished`). Opened from the settings page (Show Intro…, Check Permissions…), Skip and Done go back to the settings (`settingsDone`). Logs `intro: shown (<page>)`, `intro: finished on <page>`, `intro: asked for …`, `intro: relaunching`.

**Replaying:** Settings › General › Intro "Show Intro…" (the whole intro), Settings › Act on Selection › "Check Permissions…" (that page alone). In Poppy Dev, remove `introShown` from `~/.config/poppy-dev/config.json` and relaunch.

**Logging:** the app, the walk (elements, controls), the selection's length, the session's start (and whether the folder was trusted), each `poppy-act` request's ops, each action's result and failures; never the selected or entered text.

**Tested** (Poppy Dev's debug hook, §12.2): the native test form and a test quiz page in Safari, Chrome and Zen, each in front and in the background: capture, presses, text and code entry (`actRun`); the whole session flow on the test form (`actStart`) with the form in the background: the session pressed and entered every answer through `poppy-act`, the pill went idle → working (5 s) → done (12.5 s), and the panel stayed closed.

**Not in v1:** clicking by screen position or OCR, scrolling or multi-step tasks, other agents than Claude Code.

### 9.16 Resuming conversations on relaunch
The user asked for each session to come back with its conversation after quitting and reopening Poppy.
- **Recording:** the status hooks (§9.6) also report the agent's conversation id into `$POPPY_STATUS_FILE.conversation`; `TerminalSession` polls it with the status (like the `.model` file) into `conversationID`, and a new id saves the layout (`onConversationChange` → `manager.saveLayout()`), as `SavedSession.conversation` (§8.2). So nothing is recorded with Agent status off.
  - **Claude, Codex:** `StatusHooks.conversationCommand` on `UserPromptSubmit` (a conversation can be resumed once a prompt was sent; a `/clear` or `/resume` in the agent is picked up at the next prompt) takes the hook input's `session_id` (`grep -E -o` / `sed`, no `jq`). Claude has it as a second command in the same entry; Codex gets a separate entry, merged with its own marker `POPPY_STATUS_FILE.conversation` (so it's added beside the existing entries, and Codex asks to approve it once).
  - **opencode:** the plugin writes the root session's id at `session.created`.
  - **Antigravity:** the PreInvocation hook also takes the first `conversationId`, `conversation_id` or `cascadeId` from its input. Unverified: these names come from the `agy` binary, not from a hook's input (probing it wasn't possible here).
- **Resuming** (`StatusHooks.resuming`, only the first start of a session made from the saved layout; ids with characters other than letters, digits, `-` and `_` are ignored): `claude --resume <id>`, `codex resume <id>` (then `--no-daemon` goes before `resume`), `agy --conversation <id>`, `opencode --session <id>`; nothing for `.shell` and `.other`. Inserted after the executable word like the hooks' arguments, before them.
- **A new conversation:** `restart()` (Restart Agent, Enter after an exit, an agent or folder change) clears `conversationID` and starts fresh. So if a resume fails (e.g. the conversation was deleted, or the folder is gone and the session fell back to home), the agent exits with its error and Enter starts a new one.
- Act on Selection's sessions aren't saved, so never resumed (§9.14).

### 9.17 Send Selection
The user asked for a stripped-down Act on Selection: a hotkey that only puts the selection, or a screenshot, into the text of the last session they used, to write the rest themselves. No agent prompt, no controls, no new session.

- **Hotkey:** `config.sendHotkey` (none by default) and `config.sendEnabled` (missing, it's true when `sendHotkey` is set), Carbon id 3, a `HotKeyManager` with config key `sendHotkey`, like §9.14's.
- **Flow** (`ActController.sendHotkeyPressed`, sharing Act on Selection's `isCapturing`): Accessibility (prompted), the front app (Poppy itself is refused), then `SelectionCapture.selection(pid:)`: the same selection read as §9.14's step 3 (`AXSelectedText`, else ⌘C with the clipboard put back, ≤ 20 000 characters) without `AXManualAccessibility` or the window walk. Blank: the same region screenshot as §9.14's step 4 (Screen Recording; cancelled = nothing happens), sent as its escaped path and a space (`Attachments.pasteText`), which Claude Code attaches as an image.
- **Delivery** (`PillManager.sendToRecentSession`): the most recent pill (§7.18; a new pill if there's none) gets it through `PanelController.sendToAgent`, the pill drop's path (§9.10): pasted into the selected session (bracketed when the agent asked for it), then the panel opens on it, focused. Not pasted while that agent is waiting for an answer (the characters could answer it); the panel still opens. Nothing is submitted.
- **Settings:** a Send Selection card after Act on Selection's: a switch for `sendEnabled` (off, the hotkey's combo is kept but not registered, the Hotkey row dimmed) and Hotkey. Its permissions are Act on Selection's (Check Permissions… there). In the intro's Hotkeys page under Act on Selection, and turning it on shows the permissions page (§9.15).
- **Logging:** `send: started in <app>`, `send: selection, <n> characters` or `send: screenshot`; never the text.

### 9.18 Web sessions
The user asked to put any website in a pill, next to the agents (e.g. claude.ai instead of Claude Desktop). Another app's real window can't be put in Poppy's panel (no cross-process window embedding; Accessibility docking can't stack it with the panel or follow it across Spaces), so a session can show a web page instead of a terminal.

- **Model:** `WebSession` is a `TerminalSession` subclass (`Terminal/WebSession.swift`), so the sidebar, ⌘1–9, rename, close, dragging between pills (§7.19) and the saved layout work unchanged. Its terminal parts stay idle: no process, no status hooks (always idle, never auto-opens), no usage meter, no resume.
- **Command:** `poppy-web <url>` (`WebAddress`): `Harness.web` (SF Symbol `globe`, "Web"). `command` follows the page's current URL, so `SavedSession.command` keeps it without a new field; at launch the page reloads. An older Poppy would try to run `poppy-web` and fail in that session only.
- **New:** ＋'s ⌄ menu has Web after Terminal: a session with an empty address field focused. ⌘T in a web session opens another at the same URL.
- **View** (`WebPageView`): a 34 pt bar (back, forward, reload, address field) over a `WKWebView` in the default (persistent) website data store, shared by all web sessions. The address takes a URL (`https://` added; `http://` for localhost and 127.0.0.1) or else searches DuckDuckGo. The URL is watched with KVO, so in-page navigation counts.
- **Name and header:** the default name is the site's host without `www.` ("Web" before anything loads), numbered like folder names, and follows the site as it changes; the header path shows it too.
- **Keys** (§6.2): ⌘X, ⌘Z and ⌘⇧Z go to the first responder (cut:, undo:, redo:) when it takes them, else on as before. ⌘+/⌘–/⌘0 zoom the page instead of the terminal font. ⌘L focuses the address, ⌘R reloads, ⌘[ / ⌘] go back and forward. Restart is reload.
- **Links and files:** a link that opens a new window opens in the default browser; a script's `window.open` (often a sign-in) loads in the session. `<input type=file>` shows an open panel the way the folder picker does (§9.8).
- **Not supported:** agent or folder changes (logged and ignored), paste from Send Selection or a pill drop (logged; dropping onto the page works), JavaScript alerts, microphone and camera, web notifications, passkeys. Google sign-in is blocked in embedded web views by Google; email sign-in works.

### 9.19 Threads
Like the threads in the Claude app's Projects: a chat's agent splits work into sessions that run in parallel and report back. The user chose threads the agent starts, on this Mac (2026-12-28).

- **Who:** Claude Code chats. A thread is a normal session with `parentID` (its chat) and `branch`. Threads can't start threads, a chat has at most 8, and an Act on Selection session can't start any.
- **How the agent knows:** the SessionStart hook prints `<config dir>/bin/poppy-thread.txt` (`$POPPY_THREADS`), which Claude Code adds to the chat's context; also after `/clear` and compaction. It says to start threads only when the user asks. A chat's environment has `POPPY_SESSION` (its id), a thread's has `POPPY_THREAD`; both are stripped from Poppy's own (§9.1).
- **Parent chats** (the user's idea): Parent Chat in ＋'s ⌄ menu, a Claude chat (`isParentChat`) that gives its work to threads without being asked. The only difference is its instructions (`poppy-thread-parent.txt`): every change, build, test run and real investigation goes to a thread, one per independent piece of work; it answers quick questions itself (from the chat, a report, or a search and a file or two), plans, checks finished branches and offers to merge. It gives even read-only threads a worktree, so they can make changes later. Nothing blocks it from editing. A branch symbol marks its row (not in the rail). Saved in `SavedSession.isParentChat`, and by conversation in state.json's `parentChats` (the last 200), so one reopened from the past chats is still a parent chat; `parentSessions` has the session id of each, which the reopened one gets back (`parentSessionID(for:)`, unless a session has it now), and with it its threads and notes. ＋ and ⌘T from one start a normal chat. The item is hidden without Claude, `threads` or `statusHooks`.
- **Long-running parent chats** (2027-01-02): the user's parent chat had been compacted 5 times in 4 days and one of its threads 13 times. Like the Claude app's Projects, a parent chat now relies less on its conversation:
  - **Notes:** `poppy-thread notes --save` replaces its notes (`threads/<session id>.notes.md` in the config dir, at most 8,000 characters), `notes` prints them. A SessionStart hook of its own (`StatusHooks.notesCommand`, `$POPPY_NOTES`) gives them back at every start, `/clear` and compaction; Claude Code cuts each hook's output at 10,000 characters, which also limits the instructions. They stay after the chat is closed (it can be reopened), and after Restart Agent.
  - **Retiring threads:** a thread is reused only while its work is open. Once that's merged, or `list` shows it was compacted 2 times or more, further work goes to a new thread with a handoff in its task, and the old one is closed. (Before, every follow-up went to the same thread, kept open also after a merge.)
  - **Light checks:** it reads the report, the changed files and the test or CI result, not the whole diff, which had been about half of its command output.
- **Thread files:** `<config dir>/threads/<session id>` (`$POPPY_THREAD`) `.report` and `.compactions`. Kept across launches, removed when the thread is closed. `.compactions` has one character per compaction (`compactedCommand`, also idle compaction) and goes when a new conversation starts.
- **`poppy-thread`** (`<config dir>/bin/`, written like `poppy-act`, §9.14): `start [--here] "title"` and `send <id>` (text on stdin), `wait <id>`, `list` (status, title, branch, how often it was compacted, and the start of the task and of the last report, to match new work to a thread), `close <id>`, `notes [--save]` (parent chats). A `send` to a busy thread is held and goes in when its turn ends, so each message gets its own report. A request file `run/thread-<UUID>.json` goes to the app, which answers in `….reply`. `start`, `send` and `wait` then stay until the thread's turn ends and print its report from `….report`. The agent runs them in the background, so Claude Code itself tells the chat when one finishes: nothing is typed into a chat the user may be using.
- **Folder** (`ThreadWorktree`): a new worktree `.claude/worktrees/<title>` on a branch `thread/<title>` from the last commit (not the uncommitted changes). If the repository doesn't ignore that folder, it's added to `.git/info/exclude`. `--here`, or a folder outside git, uses the chat's folder. Claude Code's trust in the repository covers its worktrees.
- **Command:** the chat's own command (its flags included), with the task as the first message, read from a file in the attachments folder. Permission prompts are the thread's own: its row and the pill turn orange.
- **Report:** a thread's Stop hook saves its input to `$POPPY_THREAD.report` before writing "done"; `last_assistant_message` is the report (at most 20,000 characters), with the branch's commits, uncommitted files and changed files (`git diff --numstat` from where it left the main checkout's branch, at most 30). `stopReport` is only what the running agent wrote; `wait` and `list` fall back to an older one (`savedReport`), and `wait` says it's from before a restart. If `background_tasks` isn't empty the thread is only paused: the command keeps waiting, and it counts as busy for updates and the quit question (`busySessionCount`). A 2 s timer covers what no hook reports: the thread was closed, its agent exited, a paused thread ended without a status change, or it hasn't taken its task after 90 s (probably a question like folder trust).
- **Sidebar:** right under its chat and indented, in the chat's folder. A finished thread shows its dot, but doesn't count for the pill's color or badge and doesn't auto-open: it reports to the chat, not the user. If its chat is closed or moved to another pill, it shows as a normal session (until a closed parent chat is reopened).
- **Closing** (the user or `close`): the worktree and branch are removed only if there are no uncommitted or untracked files and the branch is merged into the main checkout's; otherwise both stay. Gitignored files in it go too.
- **Relaunch:** `SavedSession` has `id`, `parent`, `branch` and `task`; its last report is in its thread files; the conversation resumes (§9.16), but an interrupted turn doesn't go on by itself.
- **Off:** `"threads": false` in config.json (no switch in Settings), and with `statusHooks` false (Claude isn't told).

## 10. Liquid Glass (`GlassBackgroundView`)

`GlassBackgroundView: NSView` has `var cornerRadius: CGFloat` (its `didSet` forwards the value to the backing view) and `let contentView = NSView()`. `PillView` and `ExpandedView` are added to `contentView`.

**Native glass** is used if `#available(macOS 26, *)` and the env var `POPPY_FORCE_FALLBACK` is not `"1"`:
- An `NSGlassEffectView` subview fills self (`autoresizingMask = [.width, .height]`).
- `style = .regular`, `tintColor = nil`, `cornerRadius` is forwarded. Before `glass.contentView = contentView`, set `contentView.frame = glass.bounds` and `contentView.autoresizingMask = [.width, .height]` (in case the glass view does not size it).
- The SDK header was checked: `NSGlassEffectView` has `contentView`, `cornerRadius`, `tintColor` and `style` (`.regular` / `.clear`).

**Fallback** otherwise:
- An `NSVisualEffectView` subview fills self, with `material = .hudWindow`, `blendingMode = .behindWindow`, `state = .active`.
- Corners come from `maskImage`: a resizable rounded-rect image (`NSImage(size:flipped:drawingHandler:)` of size `2r+1` square, `capInsets = NSEdgeInsets(r, r, r, r)`, `resizingMode = .stretch`), regenerated when `cornerRadius` changes.
- `contentView` is added as a subview filling it (autoresizing).

`appLog("glass: native")` or `appLog("glass: fallback")` is logged once when the view is created.

**Content stays inside the glass** (M26): the glass draws its content with dark text over light backgrounds; content beside it stayed white on light glass (checked by screenshot). `isGlassHidden` hides only the glass effect, for the liquid overlay (§7.19). Glass adapts like that only while small, or after growing from small by an animation: the panel does (it grows from the pill), glass made large doesn't.

**Glass setting** (`glassAppearance`, the Panel card's Glass row): Automatic is the adapting above; Light and Dark keep one look over any background, for the pill, the panel and the liquid overlay's blobs. A fixed look is two things: the window's `appearance` (`.aqua` / `.darkAqua`, `GlassAppearance.appearance`, so the settings page, the close question and `labelColor` content follow) and the glass's private `_adaptiveAppearance` set to 1 (off; 2, "on", is the default; 0 is "automatic" and still adapts), by `GlassAppearance.setAdaptive` (`GlassBackgroundView.setLook`; `LiquidOverlay` on each blob it adds and when the setting changes). The appearance alone fixes only large glass: a pill-sized glass still turned light over white and dark over black with any appearance, with `tintColor` (translucent or opaque), with `.clear`, and with an appearance on the content (which only made its text the wrong color); all checked by screenshot in a probe. `_adaptiveAppearance` is looked up each time (`responds(to:)`); if a macOS update drops it, Light and Dark fall back to the appearance only and small glass adapts again. Applied at once (`PanelController.glassAppearanceChanged`, `LiquidDrag.glassAppearanceChanged`). The terminal's Follow system theme still follows the system, not this setting. Poppy Dev's state reports `appearance` (the window's appearance name, empty when Automatic) and `adaptive` (the private value, −1 without it).

## 11. Global hotkey (M6)

**Ownership (M10).** `AppDelegate` owns a `HotKeyManager` (`Hotkey/HotKeyManager.swift`) and hands it to `PanelController.hotKeys` (weak), so the settings page can show and change the hotkey (§7.9). The manager owns `GlobalHotKey?` and `current: HotKeyCombo?` (the chosen combo); recording is driven by the page's field (§11.2).

**`HotKeyManager.init(spec:action:)`**
- `isRecording` (M14): true while the shortcut field records; auto-open is skipped meanwhile (§7.15).
- `GlobalHotKey(action:)`; nil if the handler can't be installed (then there is no hotkey and the settings page's Hotkey field is disabled).
- `HotKeyCombo(spec: config.hotkey)`; if nil, log it and use `Config.defaultHotkey` (`ctrl+opt+space`).
- `register(combo)`; `current = combo` only if it returned `noErr`. Otherwise log it and continue without a hotkey (the settings page shows "None").
- `active` (M29, Act on Selection's `actEnabled`, §9.14; Send Selection's `sendEnabled`, §9.17): false keeps `current` without registering it; `setActive(_:)` registers or unregisters it, and `endRecording` registers only while active.

**`GlobalHotKey`** (`final class`, the Carbon wrapper)
- `init?(action: @escaping @MainActor () -> Void)`: `InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)`, with `spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))`. Logs the OSStatus; returns nil if non-zero. The handler stays installed for the app's lifetime.
- `register(_ combo: HotKeyCombo) -> OSStatus` (discardable): `unregister()`, then `RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: 0x506F_7079 /* 'Popy' */, id: 1), GetApplicationEventTarget(), 0, &ref)`. Logs `"hotkey <spec> registered: OSStatus N"`. On `noErr` stores the ref and `registered = combo`.
- `unregister()`: `UnregisterEventHotKey` if registered; `registered = nil`.
- `private(set) var registered: HotKeyCombo?`.

**The handler**
- `hotKeyHandler` is a file-scope `nonisolated` function matching `EventHandlerProcPtr`.
- It reads the `EventHotKeyID` with `GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, size, nil, &id)`.
- If `id.signature` is `'Popy'` and `id.id == 1` (otherwise return `eventNotHandledErr`): first `let hk = Unmanaged<GlobalHotKey>.fromOpaque(userData!).takeUnretainedValue()` **outside** any closure (`GlobalHotKey` is main-actor, therefore Sendable; the raw `userData` pointer must not be captured), then `MainActor.assumeIsolated { hk.fire() }` (`fire()` is `fileprivate` and calls the private `action`).
- It returns `noErr`.

**Which pill** (M25, `PillManager.hotkeyPressed()`, ignored while any pill animates; with no pill, New Pill): `config.hotkeyTarget`, the settings page's "Hotkey opens" pop-up in the first card (Most recent pill / Most urgent first / Each pill in turn):
- **recent:** the most recent pill's `hotkeyPressed()`, below.
- **urgent:** the first waiting session, else the first unseen done one, looking in the most recent pill first, then pill order; `hotkeyPressed(showing:)` on its pill: expanded and key on that session → collapse; expanded and key on another → select it; otherwise select it, then `hotkeyPressed()`. Nothing needs you → as recent.
- **cycle:** with a pill expanded and key and 2+ pills, collapse it and call the next pill's `hotkeyPressed()` (creation order, wrapping; a collapsed pill moves to the mouse's screen first, as below). Otherwise as recent.

**Action** (`PanelController.hotkeyPressed()`, ignored while animating)
- **Collapsed:**
  1. If `screenWithMouse()` differs from `screen(for: pillFrame)` (compared by screen number, §7.2), move the pill to the default position (§7.3) on the mouse's screen and save the state.
  2. `expand()`.
- **Expanded and `panel.isKeyWindow`:** `collapse()`.
- **Expanded and not key:** `panel.makeKeyAndOrderFront(nil)` plus first responder = `focusTarget` (becoming key also clears "done", §7.15).

### 11.1 `HotKeyCombo` (`Hotkey/HotKeyCombo.swift`, M10)
`nonisolated struct HotKeyCombo: Equatable, Sendable { var keyCode: UInt32; var modifiers: UInt32 }` (Carbon key code and Carbon modifier mask). One key table drives parsing, the canonical config string, display and recording.

**`init?(spec:)`**
- Lowercase the string and split it on `+` (empty pieces dropped).
- Modifier tokens:

  | Token | Carbon constant (cast to `UInt32`) |
  |---|---|
  | `ctrl`, `control` | `controlKey` |
  | `opt`, `option`, `alt` | `optionKey` |
  | `cmd`, `command` | `cmdKey` |
  | `shift` | `shiftKey` |

- Exactly one key token. The first token listed is canonical (written back to config.json); the others are accepted aliases:

  | Keys | Tokens | Display |
  |---|---|---|
  | `a`–`z`, `0`–`9` (`kVK_ANSI_*`, US layout) | the character | uppercase character |
  | `` ` `` `-` `=` `[` `]` `\` `;` `'` `,` `.` `/` | `grave`, `minus`, `equal`, `leftbracket`, `rightbracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash`; or the character | the character |
  | Space, Return, Tab, Escape | `space`; `return`/`enter`; `tab`; `escape`/`esc` | `Space` `↩` `⇥` `⎋` |
  | Delete, Forward Delete | `delete`/`backspace`; `forwarddelete` | `⌫` `⌦` |
  | Arrows | `left` `right` `up` `down` | `←` `→` `↑` `↓` |
  | Home, End, Page Up, Page Down | `home` `end` `pageup` `pagedown` | `↖` `↘` `⇞` `⇟` |
  | F1–F20 (`kVK_F1`…`kVK_F20`) | `f1`…`f20` | `F1`…`F20` |

- **Validity rule** (`static func check(keyCode:modifiers:) -> Problem?`, shared by parsing and recording): the key must be in the table (`.unsupportedKey`), and any key except F1–F20 needs at least one of ⌃, ⌥ or ⌘ (`.needsModifier`). ⇧ alone is not enough, since it would swallow typed capitals system-wide. (Before M10, `shift+<letter>` was accepted.)
- Invalid string: nil (the manager logs it and uses the default).

**Other members**
- `init(keyCode:modifiers:)`, used by the shortcut field after `check` passes.
- `static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32`: ⌃⌥⇧⌘ only; fn, Caps Lock and keypad flags are ignored.
- `spec`: canonical string with modifiers in the order `ctrl`, `opt`, `shift`, `cmd`, then the key, e.g. `ctrl+opt+space`.
- `displayString`: modifier symbols in Apple's order ⌃⌥⇧⌘, then the key's display, e.g. `⌃⌥Space`. `static func modifierSymbols(_:)` gives the symbols alone.

### 11.2 Recording a hotkey (`HotkeyField` in `Views/SettingsView.swift`; a separate recorder window M10–M21)
The settings page's Hotkey row (§7.9) is a push-on/push-off button showing the combo ("None" when there is none; disabled with "Hotkeys are unavailable." when `!hotKeys.canRecord`), like System Settings' shortcut fields:
- **Click:** `onBegin` → `HotKeyManager.beginRecording()` (sets `isRecording`, `hotKey.unregister()`, so pressing the current hotkey is recorded instead of toggling the panel; false if hotkeys are unavailable). The field reads "Press a shortcut", the hint "Esc to cancel." A second click cancels.
- **Keys:** an `NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged])` monitor while recording. It sees keys before `GlassPanel`'s key equivalents and its Esc/Return handling, and returns nil to swallow them; events for other windows pass through. The handler isn't `@Sendable`, so it is main-actor isolated.
  - `flagsChanged`: the field shows the held modifier symbols plus "…" (or "Press a shortcut").
  - `keyDown` repeats are swallowed. Escape with no modifiers cancels.
  - `check` fails: the hint in red, "That key can't be used." or "Add ⌃, ⌥ or ⌘ (F-keys work alone).", each followed by "Esc to cancel." Still recording.
  - Otherwise show `displayString` and call `onRecord` → `HotKeyManager.record(combo)`:
    - `register` fails: `.failed("<combo> couldn't be registered (OSStatus N). Try another.")` in red; still recording.
    - Registered: `current = combo`, then `Config.saveHotkey(combo.spec)` (§8.1). Saved: `.saved`, the recording ends. Not saved: `.notSaved`; the recording ends and the hint says in red that it's active now but resets when Poppy restarts.
- **End** (`stop()`: a save, Esc, a second click, or the page closing via `cancel()`): remove the monitor, show the combo, `onEnd` → `HotKeyManager.endRecording()`: `isRecording = false`; if `hotKey.registered != current`, `register(current)` (restores the old hotkey after a cancel or a failed attempt; on failure `current = nil`, so no hotkey that doesn't work is shown); then `onComboChanged` refreshes the page.
- Shortcuts owned by the system or another app (e.g. ⌘Space for Spotlight) are generally intercepted before they reach the shortcut field, so they can't be recorded.

## 12. Packaging (M7)

`scripts/bundle.sh` (bash, `set -euo pipefail`, first `cd`s to the repo root so it can run from anywhere). With no argument it builds **Poppy Dev** (`build/Poppy Dev.app`, executable `poppy-dev`, §12.1); `--release` builds `build/Poppy.app` (executable `poppy`), which `install.sh` uses:
1. Poppy.app (`--release`): `swift build -c release --scratch-path .build-release`, its own build folder, so Poppy Dev's builds (often run from another terminal, whose different environment made SwiftPM rebuild everything, about 2.5 min on the Intel dev machine) never evict its cache. Poppy Dev: a debug `swift build` in `.build`, shared with `swift build` and `swift test`, so only changed files recompile (the release build is whole-module, about 50 s for any change). The user asked for both (2026-10-27).
2. `rm -rf` the app, then `mkdir -p <app>/Contents/{MacOS,Resources}`.
3. Copy the binary (`--show-bin-path` of the same build) to `Contents/MacOS/<executable>`, `Sparkle.framework` from the same folder to `Contents/Frameworks/` (`ditto`, keeping its symlinks; linked, so needed to launch, though unused without a feed, §12.4), and `Resources/Info.plist` to `Contents/Info.plist`. For Poppy Dev, PlistBuddy then sets `CFBundleExecutable` `poppy-dev`, `CFBundleIdentifier` `io.github.dquigles.poppy.dev`, `CFBundleName` `Poppy Dev`, and adds `PoppyDev` = true.
   - Copy `Resources/AppIcon.icns` and `Resources/Assets.car` to `Contents/Resources/` (the app icon, §7.11).
   - `mkdir -p Contents/Resources/Logos` and copy `Resources/Logos/*.png` and `Resources/Logos/src/LICENSE-lobe-icons` into it (M11; not the `src` SVGs).
   - SwiftTerm's resource bundle (Metal shaders) is **not** copied. The Metal renderer is not enabled, and SwiftTerm deliberately doesn't use `Bundle.module`.
4. Sign. With a certificate if there is one: `POPPY_SIGN_IDENTITY` (`-` forces ad-hoc), else the first `Apple Development:` or `Developer ID Application:` identity from `security find-identity -v -p codesigning` (by SHA-1), `codesign --force --deep --timestamp=none --sign <identity>`, printing the signing authority; if there's none or it fails, `codesign --force --deep --sign -` (ad-hoc) as before. **Why:** macOS remembers Desktop/Documents/Downloads permissions (TCC) by the app's designated requirement. An ad-hoc signature's is the build's cdhash, so every rebuild looked like a new app and asked again (the user noticed); a certificate's is `identifier "io.github.dquigles.poppy" and anchor apple generic and certificate leaf[subject.CN] = …`, which survives rebuilds (checked on a scratch copy with the user's free Apple Development certificate; no Keychain prompt appeared). The agent's file access counts as Poppy's, since it runs as Poppy's child, which is why Poppy is asked at all. The certificate needs no paid Developer Program membership (a free Apple ID in Xcode creates it); a renewed certificate means one more round of prompts.
5. Print the app path (and, for Poppy Dev, the command that runs it).

**`Resources/Info.plist`**

| Key | Value |
|---|---|
| `CFBundleExecutable` | `poppy` |
| `CFBundleIdentifier` | `io.github.dquigles.poppy` (was `local.poppy` until the GitHub release setup; nothing reads it, and Poppy's state lives in `~/.config/poppy`, so the change carries nothing over) |
| `CFBundleName` | `Poppy` |
| `CFBundlePackageType` | `APPL` |
| `CFBundleShortVersionString` | `0.1.6` (release.sh can override it with `POPPY_VERSION`) |
| `CFBundleVersion` | `1` |
| `LSMinimumSystemVersion` | `14.0` |
| `LSUIElement` | `true` |
| `NSHighResolutionCapable` | `true` |
| `CFBundleIconFile`, `CFBundleIconName` | `AppIcon` (§7.11) |

`.gitignore` adds `/build`.

**Distribution from source.** Poppy is distributed as source on GitHub, and as a downloadable DMG (§12.3) (`README.md`, MIT `LICENSE`): users clone and run `scripts/install.sh`. A locally built app carries no quarantine flag, so Gatekeeper never asks, and no Apple Developer ID or notarization is needed. `bundle.sh` builds for the machine's own architecture, so Apple Silicon users get an arm64 build (the arm64 cross-compile was checked on the Intel dev machine with `swift build -c release --arch arm64`). The ad-hoc signature stays: Apple Silicon refuses unsigned binaries.

`scripts/install.sh` (bash, `set -euo pipefail`, `cd`s to the repo root):
1. Checks for Swift ≥ 6.2 and the macOS 26 SDK (`xcrun --sdk macosx --show-sdk-version`), and says to install Xcode 26 or its Command Line Tools otherwise.
2. Runs `bundle.sh --release`.
3. `APP_DIR` (default `/Applications` if writable, else `~/Applications`): stops a running Poppy with `pkill -x poppy` (waits up to 5 s; not an AppleScript quit, which would ask for Automation access; Poppy Dev runs as `poppy-dev`, so it's spared), replaces `Poppy.app` there with `ditto`.
4. Writes the `poppy` wrapper to `BIN_DIR` (default `~/.local/bin`, §9.9), mode 755; prints the `export PATH` line if `BIN_DIR` isn't on `PATH`, and a note if `~/.zshrc`/`~/.bashrc` define a `poppy()` function.
5. `open`s the app.

### 12.1 Poppy Dev (M23)
A second copy for working on Poppy from inside Poppy: the agent runs in the installed Poppy, builds Poppy Dev with `./scripts/bundle.sh` and runs `"build/Poppy Dev.app/Contents/MacOS/poppy-dev"`, so testing a change never stops the agent doing the work. `install.sh` (run from a normal terminal, since it stops the installed Poppy) updates the real one.
- **Detection:** `AppVariant.isDev` is true when the bundle's Info.plist has `PoppyDev` = true, or `POPPY_DEV=1` is in the environment (for an unbundled `swift run`). `AppVariant.name` is "Poppy Dev" or "Poppy".
- **Separate from the installed Poppy:** bundle ID `io.github.dquigles.poppy.dev` (LaunchServices, the `open -a` of §9.9 and TCC permissions treat it as another app; it asks once for Desktop/Documents), executable `poppy-dev` (process name; `install.sh`'s `pkill -x poppy` spares it), and `ConfigPaths.directory` = `~/.config/poppy-dev/` (config, state, its Claude hooks file, `run/` status and request files), so testing never changes the real Poppy's settings, pill position or size.
- **No hotkey by default:** `Config.defaultHotkey` is `""` for Poppy Dev, and `HotKeyManager` treats an empty spec as none (logs `no hotkey set`; the settings page shows "None" and can record one, saved to its own config). A dev copy never takes the installed Poppy's hotkey.
- **Shared, by design:** the global status hooks of Codex, Antigravity and opencode (§9.6) do nothing without `POPPY_STATUS_FILE`, which each copy sets for its own agent, so both copies use the same entries. A change to those hooks' text, tested in Poppy Dev, rewrites them for the installed Poppy too.
- **DEV tag:** a purple capsule (not a status color) with "DEV" (6.5 pt heavy, white), 9 pt high, centered 2 pt above the pill's bottom edge; it takes no clicks, drags or drops and isn't an accessibility element. The menu bar tooltip, "Quit Poppy Dev" and the startup log line use `AppVariant.name`.
- `scripts/dev.sh` rebuilds it (`bundle.sh`), stops a running `poppy-dev` (waits up to 5 s), and starts the new one with `nohup` in the background, stdout/stderr to `build/poppy-dev.log`; it fails with the log if the process is gone after 1 s. `--stop` only stops it. Claude Code sessions run it after each code change (CLAUDE.md), so the user tests on the DEV pill.
- No `poppy` command is installed for it; `"build/Poppy Dev.app/Contents/MacOS/poppy-dev" --cli <args>` works the same way (§9.9).

### 12.2 Debug hook and scripted tests (M24)
**Demo recordings:** started with `POPPY_HIDE_DEV_TAG=1` in its environment, Poppy Dev shows no DEV tag on its pills (`AppVariant.showsDevTag`), so a scripted demo looks like Poppy. Used with Cap's CLI to record the README GIF and demo video (2026-10-27).

**`DebugHook`** (`App/DebugHook.swift`) lets scripts drive Poppy Dev without the mouse. `AppDelegate` creates it only when `AppVariant.isDev`, so the installed Poppy never has it.
- **Reading commands:** every 0.1 s it reads `debug-cmd-<id>.json` from Poppy Dev's own `run/` folder (the same folder, and the same trust, as the `poppy` command's request files, §9.9). Each command is `{id, op, index?, command?, directory?, name?, key?, value?, width?, pill?, new?, newPill?, target?, x?, y?}` (`target`, `x`, `y` since M26), deleted after it's read.
- **Pill ops** (M25, `PillManager.debugRun`): `newPill` (command, directory, value: show), `hotkey` (the hotkey's handler), `hotkeyTarget` (key), `apply` (a `LaunchRequest`: directory, command, new, newPill, value: show), `openPill` (pill), `statusMenu` (builds the menu bar menu), `reloadLayout` (reads back the saved pills), and since M26 `dropRow` (row `index` of `pill` onto pill `target`, or with no target out to a new pill at `x`, `y`), `dropPill` (`pill` merged into `target`) and `liquidHold` (`value`: hold `pill`'s glass in the liquid overlay at rest, to compare its look).
- **Act on Selection ops** (M28, `ActController.debugRun`): `actCapture` (reads the front app now: selection and controls, no screenshot), `actStart` (starts the session on the last capture with `command` as the selection) and `actRun` (`command`: an `ActPlan` as JSON, run on the last capture); `actSend` pastes `command` as Send Selection does after its capture (§9.17). Every answer then has `act`: the last capture's id, app, window, selection and controls. Each session in a pill's state also has `screen`, its visible terminal text. A pill's state also has `mouse` (the pointer) and `screen` (its screen's visible frame), so the fade test can open the panel away from the pointer.
- **Running them:** every other op goes to pill `pill` (default the most recent), whose `PanelController.debugRun` runs it through the same code as the UI. The ops are:
  - `state`;
  - `new`, `click`, `close`, `confirm` (value: close or cancel), `rename` (name, or null to cancel), `restart`;
  - `type` (2026-10-27, for scripted demos with a real agent): pastes `name` into session `index`'s terminal (sanitized like any paste, §9.10), then Return 0.3 s later unless `value` is false; or, with `key` (`up`, `down`, `left`, `right`, `escape`), presses that key instead (e.g. answering Claude Code's folder-trust question);
  - `cmdT`, `cmdW`, `cmdN` (through GlassPanel's callbacks, as the keys);
  - `rail`, `dragSidebar` (width), `moveRow` (index to `target`, M26);
  - `drag` (M26): one step of a scripted mouse drag at `x`, `y`, `key` one of `rowBegin` (index), `rowMove`, `rowEnd`, `pillMove`, `pillEnd`; it runs the same code as the mouse, with `DragPointer.scripted` standing in for the mouse position;
  - `expand` (value: focus), `collapse`, `focus` (make key, then put the `blur` panel away: the other order can leave Poppy Dev without a key window and inactive, so the panel never got the keyboard back);
  - `blur` (a 1×1 transparent stand-in panel takes key, so the panel is expanded but not key);
  - `autoOpen` (key, value);
  - `settings` (value);
  - `snapshot` (a PNG of the panel's content over the window color, at the path given as `directory`; glass and vibrant text don't render; `name: "settings"` the whole settings page);
  - M29: `intro` (`key`: the page; `value: false` ends it like Skip); `probe` with `name: "intro-<page>"` draws that page of a fresh intro (bar included, 520 pt high) with the real state; the state has `intro` (the page shown, or empty).
  - M27: `probe` (a fresh settings page, `name: "settings"`, or header drawn offscreen over a plain window at `width`, light or dark by `value`, to check layout; dark doesn't render reliably), `pin`, `setting` (`key` one of the Panel/Terminal/General keys, with `value` or, for numbers, `width`; `glassAppearance` takes its choice in `name`).
- **Answering:** it writes `debug-state-<id>.json` with `manager.debugState(for:)`: `pills` (each one's `state`, `key`, `x`/`y`, `selected` and sessions), `recent`, `hotkeyTarget`, `menuPills` (the menu bar's pill list as last built), and the targeted pill's `debugState()`: the panel (`state`, `frame` (M26), `animating`, `key`, `settings`, M27's `pinned`, `pillHidden`, `visible`, `fade`, `clickOutsideMonitor`, `confirm`, `confirmAligned`, `sidebarWidth`, `terminalWidth`, `rail`, `sidebarScrolls`, `selected`, `header`, the pill's `status`, `badge` and `label`, `autoOpenedFor`) and every session (`id`, `name`, `custom`, `command`, `directory`, `status`, `statusFile`, `pid`, `exited`, `shown`), plus `error` if the op failed. It logs `debug hook: <op>`.

**`scripts/test-sessions.py`** (run with `./scripts/dev.sh && ./scripts/test-sessions.py`):
- **How it works:** it starts fake agents (`cat` in temporary folders) and fakes their hooks by writing status words into each session's status file, exactly as the hooks do (§9.6). Then it checks the state.
- **What it covers:**
  - one session as before;
  - names and numbering, unique status files, status never crossing between sessions;
  - the most urgent color and the badge count;
  - Auto-Open: busy (no switch), expanded but not key (selects), collapsed (expands on it, collapses after the answer), no collapse on another session's answer;
  - done seen only when looked at;
  - rename, the rail, the sidebar drag (range, snap, reopen), scrolling only when rows overflow, keys blocked under the settings page, ⌘T copying the selected session;
  - closing: idle (no question, the agent ends), working (question, aligned, ⌘W ignored, Cancel, Close, ⌘T cancels), the selected one (neighbor selected);
  - an exited agent keeping its row;
  - back to one session.
- **While it runs:** Poppy Dev briefly takes the keyboard when a test needs the panel focused. A click in another app meanwhile collapses the panel (§6.3) and can fail a test. At the end it puts the Auto-Open settings back.
- **What it can't check:** real key presses, hover, the look on glass. Those stay in the user's manual test.

**`scripts/test-drag.py`** (M26; `./scripts/dev.sh && ./scripts/test-drag.py`): restarts Poppy Dev with `cat` agents and covers reordering, a working session dragged out to a new pill (same agent, status still shown, rewired), dropped onto a collapsed pill (position, selection, collapsed kept; source sidebar hidden), Auto-Open from a moved session, merging a 3-session pill into a 2-session one (order, position, selection, no restarts, saved), a pill dropped onto an open panel, and unique names and status files. The look of the liquid effects was checked separately with screenshots of `drag` steps; feel and real mouse drags stay in the user's test.

**On GitHub Actions** (`.github/workflows/tests.yml`, at the user's request so the tests don't have to run on their Mac): on every push to `main`, pull request and by hand, on `macos-26` runners (Xcode 26, Swift 6.2; free for a public repo). Job 1: `swift build` and `swift test`. Job 2: Poppy Dev built and signed ad-hoc (`POPPY_SIGN_IDENTITY=-`), a config with `command: cat` and `introShown: true` (a fresh runner has none: the intro would show and `claude` isn't installed), then `test-features.py`, `test-pills.py`, `test-drag.py` and `test-sessions.py` (between `dev.sh` and `dev.sh --stop`) on the runner's desktop, each run even if one before failed; `build/poppy-dev.log` is uploaded. A failure in either job fails the run (job 2 was `continue-on-error` for its first two runs, which passed; the user then made it count). Not a required check: the user pushes straight to `main`. Not covered there either: what needs Accessibility or Screen Recording (no way to allow them on a runner), and the user's manual test.

**Unit tests** (`swift test`, `Tests/poppyTests/`; added at the user's request after §9.16): the logic that needs no app: hook commands run through `/bin/sh` with fake hook input (status words, `session_id` capture, Antigravity's model and conversation), argument insertion and `resuming`, Claude's settings overlay, the Codex merge (new file, old install gaining only the conversation entry, idempotent, symlinks, files left alone), `Config` decoding (defaults, wrong types, clamping, `actEnabled`, bad agents), `SavedSession`/`PanelState` old files, paths, `Harness`/`AgentProfile`/the profile list, the agent environment, usage windows and reports and each source's parsing (`ClaudeUsage.report(fromText:)`, `resetDate`, `CodexUsage`/`AntigravityUsage.report(fromResponse:)`, split out of `fetch` for this), hotkey strings, paste sanitizing and escaping, the `poppy` command's options and request files, Act on Selection's prompt, and the terminal look. They never write Poppy's own config (tests use temp folders). Found on the way: `pillTitle` didn't skip `NAME=value` words (`FOO=1 codex` was named "FOO=1" in the Agent menu); fixed.

**`scripts/test-features.py`** (`./scripts/dev.sh && ./scripts/test-features.py`): restarts Poppy Dev with `cat` and fake `claude`/`codex`/`opencode` scripts that log their arguments, with `CODEX_HOME` and `XDG_CONFIG_HOME` in a temp folder (so the hooks it installs never touch the user's), and restores Poppy Dev's files at the end. It covers resuming (§9.16: ids recorded and saved, Codex's hooks file and the opencode plugin, a relaunch resuming each agent with the right flags, a new id replacing the old, Restart starting fresh and forgetting it, an unsafe id never resumed), Fold when you send a prompt (§7.15: off, on, after answering, once per turn, not unfocused, pinned, under settings or for a background session), the Panel settings (§6.3 fold outside and the pin, §7.21 hide the pill, §7.20 fade, numbers clamped and saved, switches saved) the intro's pages and Skip (§9.15), and Send Selection's delivery (§9.17, `actSend`: pasted and opened, not pasted into a waiting agent). The debug state's sessions gained `conversation`. The fade test first drags the pill to a screen corner where its open panel isn't under the pointer (hovering keeps it at full opacity; with the pill at (300, 300) the panel covered the middle of the screen, where the pointer usually is, so the test always failed), and puts it back after. A Python error in a test fails that test instead of skipping the teardown that restores Poppy Dev's files. Not covered: Act on Selection's capture and actions (they need another app and a real agent).

**`scripts/test-pills.py`** (M25; `./scripts/dev.sh && ./scripts/test-pills.py`): restarts Poppy Dev with a pre-M25 `state.json` and `command` `cat`, and covers the old file loading as one pill, new pills not overlapping, one open at a time, the menu bar's pill list, the three hotkey modes, Auto-Open busy in another pill and across pills, `poppy` reuse / `-c` / `--new` / `--new-pill` / `-b`, the saved layout, a relaunch restoring it with fresh agents, a missing folder starting at home, and closing every pill then the hotkey making one. At the end it restores Poppy Dev's `config.json` and `state.json` and starts it again.

### 12.3 Downloadable release
The user joined the Apple Developer Program (2026-10-28) to ship a DMG others can open. `scripts/release.sh` (bash, `set -euo pipefail`, `cd`s to the repo root) builds `build/dist/Poppy-<version>.dmg` and `build/dist/appcast.xml`, and never touches `build/Poppy.app` or the installed Poppy:
1. Finds the first `Developer ID Application:` identity (or `POPPY_SIGN_IDENTITY`) and checks the notarytool Keychain profile `poppy-notary` (or `POPPY_NOTARY_PROFILE`, saved with `xcrun notarytool store-credentials`); fails with how to create whichever is missing. `--no-notarize` skips the profile and both notarizations (any identity works then, e.g. Apple Development to check the build).
2. **Version:** `POPPY_VERSION` (the release workflow passes the tag without its `v`), else Info.plist's `CFBundleShortVersionString`; digits and dots only. **Build number** (`CFBundleVersion`, what Sparkle compares): `git rev-list --count HEAD`, which only grows on `main`.
3. Builds `swift build -c release --triple <arch>-apple-macosx14.0 --scratch-path .build-dist` for arm64 and x86_64 and joins them with `lipo` (universal). `--arch arm64 --arch x86_64` goes through xcbuild, which fails on SwiftTerm's build plugin ("missing target … SwiftTermBuildInfoPlugin"). The user chose one universal DMG over one per chip (2026-10-28).
4. Assembles `build/dist/Poppy.app` like §12's step 3, with the version, build number, `SUFeedURL`, `SUPublicEDKey` and `SUEnableAutomaticChecks` = true added to its Info.plist (§12.4), and Sparkle.framework without its XPC services (only for sandboxed apps). Signs inside out, each `--options runtime --timestamp` (hardened runtime and a secure timestamp, required for notarization; no entitlements): Sparkle's `Autoupdate`, `Updater.app`, the framework, the app. Notarizes a zip of the app (`notarytool submit --wait`) and staples it, so it opens offline once copied out of the DMG.
5. A DMG (`hdiutil` UDZO, HFS+, the app and an `/Applications` link), signed, notarized, stapled, and checked with `spctl --assess --type open`.
6. The appcast (§12.4), its enclosure signed by Sparkle's `sign_update` with `SPARKLE_PRIVATE_KEY` (on stdin, `--ed-key-file -`) or else the login Keychain's key (account `poppy`).

The first notarization of the new team took about 40 minutes, the DMG's under one. Sparkle makes the DMG about 4.7 MB (3.6 MB without).

### 12.4 Updates (Sparkle)
The user asked for updates in the downloaded Poppy (2026-10-28). `Updater` (`App/Updater.swift`) owns an `SPUStandardUpdaterController` (started at once, the standard user driver), created by `AppDelegate` only when `Updater.isAvailable`: not Poppy Dev, and Info.plist has `SUFeedURL`. Only release.sh adds the feed, so a build from install.sh or bundle.sh never updates itself (it's updated from source), though Sparkle.framework is in it.
- **Feed:** `https://github.com/dquigles/poppy/releases/latest/download/appcast.xml`: every release uploads its own one-item appcast, and GitHub's `latest` link (prereleases excluded) redirects to the newest. The item: version and build number, `minimumSystemVersion` 14.0, the release page as release notes, and the DMG's URL `…/releases/download/v<version>/Poppy-<version>.dmg` with its EdDSA signature and length.
- **Keys:** EdDSA, made with Sparkle's `generate_keys --account poppy` (the private key in the user's login Keychain; also the `SPARKLE_PRIVATE_KEY` secret for the workflow, exported with `-x`). The public key is in release.sh. Losing the private key means installed copies can't take another update (only a manual download), so the user keeps a backup.
- **Checks:** automatic (`SUEnableAutomaticChecks`, so Sparkle doesn't ask at the second launch), Sparkle's default of once a day. Poppy is `LSUIElement` and never activates by itself, so `supportsGentleScheduledUpdateReminders` is true: a scheduled check's update shows without taking focus, and the Poppy menu's item reads "Update Available…" until that update session ends (`standardUserDriverWillHandleShowingUpdate` when not user-initiated, `standardUserDriverWillFinishUpdateSession`). The item (`menuItem()`, enabled with `canCheckForUpdates`) activates Poppy, as for the quit question (§4), and calls `checkForUpdates`.
- **Automatic install** (`config.autoUpdate`, default true; config.json only, read at launch): the user asked for updates without clicking (2026-12-17). Checks every hour (`updateCheckInterval`) and downloads silently (`automaticallyDownloadsUpdates`). Poppy rarely quits, so instead of installing on quit, `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` keeps the block and, every 30 s, calls it once `PillManager.isQuietForUpdate`: no session working or waiting and no panel open. Sparkle then installs and relaunches Poppy; the layout comes back with each conversation resumed (§8.2, §9.16) and web sessions reloaded (§9.18). With `autoUpdate` false, Sparkle behaves as above (daily check, a gentle reminder, install on quit or from the prompt).
- **Logging:** `updater: started, automatic checks on|off, automatic install on|off`, `updater: checking`, `updater: <version> available`, `updater: <version> downloaded; installing when no agent is busy`, `updater: installing and relaunching`.

### 12.5 Release workflow
`.github/workflows/release.yml`, at the user's request: a pushed `v*` tag (on `main`) runs on `macos-26` (checkout with full history, for the build number):
1. A keychain of its own in `$RUNNER_TEMP` (random password, 2 h lock timeout), the Developer ID `.p12` imported from `DEVELOPER_ID_P12` (base64) with `DEVELOPER_ID_P12_PASSWORD`, the partition list set so codesign can use it without a prompt, added to the search list and made the default.
2. `notarytool store-credentials poppy-notary` from `APPLE_ID`, `NOTARY_PASSWORD` (an app-specific password) and the team ID `BKRJX365JM`, into that keychain.
3. `POPPY_VERSION=<tag without v> ./scripts/release.sh` with `SPARKLE_PRIVATE_KEY`.
4. `gh release create <tag>` with the DMG and `appcast.xml`, title "Poppy <version>", GitHub's generated notes.
5. The Homebrew cask (`Casks/poppy.rb` in github.com/dquigles/homebrew-tap, `brew install --cask dquigles/tap/poppy`) gets the new `version` and the DMG's `sha256`, committed and pushed as github-actions[bot] with `HOMEBREW_TAP_TOKEN` (a fine-grained token with Contents read and write on that repo only). Without the secret the step warns and the release still succeeds. The cask has `auto_updates true`, so Homebrew leaves updating an installed Poppy to Sparkle (§12.4).

The secrets are set by the user (`gh secret set`); Claude may not write secrets. The five for signing and notarizing, plus `HOMEBREW_TAP_TOKEN` (added 2026-12-17).

## 13. Milestones (each builds and runs on its own)

| M | Adds | Temporary behavior |
|---|---|---|
| M1 | `main.swift`, `Log.swift`, `App/AppDelegate.swift`; package/target `poppy` with `defaultIsolation`; `.vscode/launch.json` targets `poppy` | No window. Logs the startup line and keeps running. |
| M2 | `Window/GlassPanel.swift`, minimal `PanelController` | See the M2 spike below. |
| M3 | `Views/GlassBackgroundView.swift`, `Views/PillView.swift` | The panel becomes the 168×44 pill at the default position with `allowsKey = false`. Left-click (no drag) only logs "pill clicked". Right-click shows the context menu (Restart disabled). `pillTitle` is `claude` (Config arrives in M4); `PanelController.init()` takes no arguments. Drag end clamps and updates `pillFrame` but does not save (PanelState arrives in M4), and the position resets on relaunch. The M2 spike is removed. |
| M4 | full `PanelController` (§5–7), `Views/ExpandedView.swift`, `Config/Config.swift` (Config + PanelState, complete) | `contentHost` holds the placeholder text field. `session` is nil. |
| M5 | SwiftTerm, `Terminal/*` | — |
| M6 | `Hotkey/GlobalHotKey.swift` | — |
| M7 | `scripts/bundle.sh`, `Resources/Info.plist`, `.gitignore` `/build` | — |
| M8 | Menu bar item (§7.12); `PanelController.makeMenu()` shared with the context menu (§7.10) | — |
| M9 | Click outside collapses (§6.3); collapse button removed (§7.9) | — |
| M10 | `HotKeyCombo` with more keys (§11.1), `HotKeyManager`, register/unregister `GlobalHotKey` (§11), the recorder (§11.2), hotkey shown in the Set Hotkey menu item and the Collapse item removed (§7.10), `Config.saveHotkey` (§8.1) | — |
| M11 | `Views/HarnessLogo.swift`, `Resources/Logos/` (PNGs + SVG sources), `scripts/render-logos.swift`, logo copy in `bundle.sh`; the pill becomes a 44×44 circle with just the harness logo, unrecognized CLIs show the Poppy logo, and the menu bar icon becomes the Poppy logo (§7.11, §7.12, §12) | — |
| M12 | `Terminal/AgentCatalog.swift`; Agent submenu with installed check, `TerminalSession.switchCommand(to:)`, `PillView.update`, `HeaderView.setTitle`, `Config.agents` and `saveValue` (§9.5, §7.10, §8.1) | — |
| M13 | Expanded panel resizable by edges/corners, terminal reflows while dragging (coalesced, ~20/s) and on release (§7.13); pill size presets Small/Medium/Large in the menu (§7.14); `PanelState.pillDiameter`/`expandedSize` (§8.2) | — |
| M14 | `Terminal/AgentStatus.swift`; status file + polling in `TerminalSession`; hooks for Claude (`--settings`), Codex, Gemini, opencode; pill tint; Auto-Open menu and `GlassPanel` key guard; config flags (§9.6, §7.15, §8.1) | — |
| M15 | `Usage/*`, `Terminal/ChildProcess.swift` (probe refactored onto it), `Views/UsageBar.swift`; usage footer in the expanded view, usage ring on the pill, Show Usage menu item, `showUsage` flag (§9.7, §7.9, §7.10, §7.11, §8.1) | — |
| M16 | Working Directory menu (recents, Choose Folder…), `apply`/`changeAgent`, `TerminalSession.switchTo(command:directory:)` (replacing `switchCommand`), header title = directory name, `PanelState.recentDirectories`, open-documents handling and the `public.folder` document type (Info.plist); `App/LaunchRequest.swift`, `App/CommandLineClient.swift`, the `--cli` branch in `main.swift`, the `poppy` shell function with flags; the round-petal menu bar icon `poppy-menubar` (§9.8, §9.9, §7.9, §7.10, §7.11, §7.12, §8) | — |
| M17 | `Terminal/Attachments.swift`; ⌘V of images/files, drag and drop onto the terminal and the pill (§9.10); a Take Screenshot menu item was removed after M17 at the user's request | — |
| M18 | `NSWindow.didChangeOcclusionStateNotification` observer, `awaitingReveal`, `armReveal()`/`reveal()`/`revealIfArmed()` and the reveal watchdog in `PanelController`; `wantsLayer = true` in `GlassBackgroundView`: the panel fades in with a Liquid Glass scale spring when it reappears after a Space swipe (§7.16) | — |
| M19 | Antigravity CLI (`agy`) as a built-in agent: `Harness.antigravity`, catalog entry, logo, CLI help, and a Poppy-owned status plugin in `~/.gemini/config/plugins/poppy-status/`; README (agent list, `-a` help, status hooks, uninstall); Gemini CLI support removed (§9.6, §9.11) | — |
| M20 | Antigravity usage meter: `AntigravityUsage` (`agy -p /usage --output-format json`), per-group weekly windows named Gemini / Claude/GPT, the ring following the model in use via a `.model` file written by the `PreInvocation` hook (§9.12) | — |
| M21 | Claude usage from `claude -p /usage --output-format json --no-session-persistence --setting-sources project` in a temp folder (text parsed), replacing the Keychain token + OAuth endpoint; no fallback (§9.13) | — |
| M22 | `Views/SettingsView.swift`; the settings page in the expanded view (Agent, Working directory, Hotkey, Pill size, Usage meters, Agent status, Auto-Open, Edit config.json…), opened by "Settings…" or ⌘, (from the pill with the expand animation), with "Settings" and Done in the header; Pill Size, Auto-Open, Show Usage and Set Hotkey leave the menu; the hotkey recorder window is replaced by an inline shortcut field (`Hotkey/HotKeyRecorder.swift` removed) (§7.9, §7.10, §6.2, §11.2) | — |
| M23 | `App/AppVariant.swift`; `bundle.sh` builds Poppy Dev by default (`--release` for Poppy.app, used by `install.sh`): own bundle ID, `poppy-dev` executable, `~/.config/poppy-dev/`, no default hotkey, DEV tag on the pill (§12.1) | — |
| M24 | Sessions and the sidebar in one pill: `Views/SidebarView.swift`, `ConfirmView`, `TerminalSession` id/name/attach/detach, `PanelController` sessions (＋, ⌘T, ⌘W, ⌘1–9, New/Rename/Close Session, close question, rename, auto-numbered names), the pill's most-urgent color, badge and label, per-session done seen and Auto-Open, usage following the selected session; app-wide status-file generation (§9.6); `App/DebugHook.swift` and `scripts/test-sessions.py` for Poppy Dev (§7.17, §7.11, §7.15, §9.7, §12.2) | The layout isn't saved: a relaunch starts one session (M25). The last session can't be closed. |
| M25 | Several pills: `App/PillManager.swift` (pills, most recent, one expanded at a time, placement without overlap, global settings, the menu bar menu with its pill list, New Pill), "Hotkey opens" (`hotkeyTarget`: recent / urgent / cycle), Auto-Open across pills, `poppy` reuse-or-add with `--new` / `--new-pill`, closing the last session removes the pill (none left: menu bar only), the saved layout (`PanelState.pills`, old files migrate), the app-wide usage cache; `scripts/test-pills.py` (§7.18, §8.2, §9.7, §9.9, §11, §12.2) | — |
| M26 | Dragging between pills: row reorder, a row out to a new pill or onto a pill, a pill onto a pill or an open panel (sessions keep running, rewired, layout saved); the Liquid Glass effects (`App/LiquidDrag.swift`, `Window/LiquidOverlay.swift`: merging glass, a row chip turning into a pill, the pill content fade, the sidebar preview with an empty slot and the chip snapping into it), the plain image and highlight without them; content back inside the glass with only its backdrop hidden to lend it; `scripts/test-drag.py` and the `drag`, `dropRow`, `dropPill`, `moveRow`, `liquidHold` debug ops (§7.8, §7.19, §10, §12.2) | — |
| M27 | More settings: keep open (`foldOnClickOutside`, the per-pill pin, the fold button, Collapse in the menu), fade when not focused, hide the pill (menu bar Show, status-tinted icon, App Nap token), the terminal's look (`Terminal/TerminalLook.swift`: font, size and ⌘+/⌘–/⌘0, Dark / Light / Follow system, opacity, cursor), copy on select, confirm before quitting, launch at login (`App/LaunchAtLogin.swift`); Panel, Terminal and General cards (§4, §6.3, §7.9, §7.20, §7.21, §9.1) | — |
| M28 | Act on Selection: `Act/` (capture, prompt, `poppy-act` client, runner, controller), Act sessions (`startCommand`, `isTransient`, `addActSession`), several `GlobalHotKey`s by id, `HotKeyManager` per config key, the settings card, `actCapture`/`actStart`/`actRun` debug ops and each session's `screen` (§9.14, §11, §12.2) | No screenshot-and-click fallback, no multi-step tasks |
| M29 | Intro and setup: `Views/IntroView.swift` on the settings page (welcome, agent, hotkeys, permissions with Act on Selection on, finishing touches), live checks, `introShown` and `actEnabled` (`HotKeyManager.setActive`), Show Intro… and Check Permissions… in Settings, the `intro` debug op and intro probes (§9.15, §9.14, §8.1, §11, §12.2) | — |

**M2 spike:**
- A 240×80 panel at the default bottom-right position (16 pt margin).
- Content is an `NSVisualEffectView` (`.hudWindow`, `.behindWindow`, `.active`, `layer.cornerRadius = 16`, `masksToBounds`) containing an editable `NSTextField`.
- `allowsKey = true` permanently.
- Left mouse-down on the panel's background view logs `NSWorkspace.shared.frontmostApplication?.localizedName`.
- Right-click shows a menu with only Quit.

## 14. Known risks (verify during the milestone noted)

1. Overlay on fullscreen Spaces and following Spaces, both unbundled (`swift run`) and bundled: M2, M7.
2. Keyboard focus returning to the underlying app on collapse (§6.1): M4.
3. Whether `NSGlassEffectView` looks right on a borderless clear panel, and whether the un-animated corner-radius change looks acceptable: M3, M4.
4. Right-click `NSMenu` in a never-activated app: M2.
5. PATH and LANG when launched from Finder: M7.
6. Whether `@preconcurrency` conformance, `defaultIsolation` and the Carbon handler compile cleanly in Swift 6: M1 (`defaultIsolation`), M5, M6.
7. Carbon hotkey on macOS 26, and conflicts with ⌃⌥Space: M6.
8. Whether SwiftTerm's `backgroundOpacity` looks good over glass: M5.
9. Whether `panel.animator().setFrame` honors `ctx.timingFunction` (easing only; judged by eye): M4.
10. The menu bar item's menu doesn't activate Poppy or take key/frontmost from the underlying app, collapsed or expanded: M8.
11. Whether the global mouse monitor fires for clicks on other apps over fullscreen Spaces, on the desktop, and on other menu bar items, without Accessibility permission, both unbundled and bundled; and that dragging a file from Finder into the expanded terminal doesn't collapse it: M9.
12. (M10–M21, the recorder window) Whether the recorder panel becomes key and receives keys (including ⌘ combos) without activating Poppy, over fullscreen apps too, and whether a changed hotkey takes effect immediately; the recorder can always be dismissed; and keyboard focus returns to the underlying app after it closes over the collapsed pill: M10.
13. Whether the 44×44 glass circle keeps a good rim and shadow, whether template logos read well on glass in light and dark, and whether the Poppy logo is legible at 18 pt in the menu bar: M11.
14. Whether the installed-CLI probe (an interactive login shell without a tty) finishes quickly and finds aliases, including from the Finder-launched app; that under `swift run` it never touches the launching terminal; and whether switching agents cleanly ends the old one and starts the new one: M12.
15. Whether system edge/corner resizing works on the non-activating titled panel (cursors, all edges, over fullscreen apps), whether the terminal reflows smoothly while dragging without garbling the agent's display, and whether the smaller and larger pills keep a good glass rim: M13.
16. Whether each agent's hooks fire as mapped (Claude via `--settings`, Codex after approving the new hooks, Gemini, opencode's `chat.message`/`permission.ask` hook names), whether Codex's PostToolUse and Gemini's AfterTool report working after an approval, whether Codex/Gemini need hooks switched on in their settings, whether opencode's plugin directory is `plugins/` (not the older `plugin/`), and whether auto-open steals focus acceptably (key guard) and collapses back after answering: M14.
17. Whether the Keychain read via `/usr/bin/security` works without a prompt (or after one "Always Allow") in both the unbundled and bundled app; whether the undocumented Claude usage endpoint keeps answering at this cadence without 429s; whether `codex app-server` answers through the login shell within the timeout; whether the ring reads well on the glass at all three pill sizes: M15. (Superseded in M21: Poppy no longer reads the Keychain or calls the endpoint for Claude, §9.13.)
18. Whether Choose Folder…'s open panel appears over a fullscreen app's Space and takes typing, and whether activation goes back to the previous app afterward (fullscreen included); whether `open -g -a <bundle> <file>` routes to the running bundled app without bringing it forward (verified from a script: Obsidian stayed frontmost), and whether the client's request is always picked up (once, right after a rebuild, it wasn't; not reproduced): M16.
19. Whether Claude Code and Codex attach an image from a bracketed-paste path in Poppy (as from a terminal drop); whether drops reach the non-activating panel and the pill over fullscreen apps; whether the screenshot thumbnail's drag arrives as a file promise or a file URL: M17.
20. Whether the reveal ever shows one frame of the old content at full opacity before the fade; whether a layer transform animation on the content view renders the native glass correctly (rim, refraction) while scaling and while fading under a partly transparent ancestor (could not be checked by screenshot: no Screen Recording permission for the probe; fallback: fade only); whether the rim follows the glass smoothly with a per-frame `invalidateShadow()` (it popped in at the end with the shadow off; M18 test), and whether the titled expanded key window shows a wrong outline while `hasShadow` is off; whether the panel can ever be left transparent: M18.
21. In Poppy itself: blue while working, green when done, blue during a permission prompt (expected); whether `Stop` also fires after an Esc interrupt or a failed/rate-limited model call (else the pill stays blue until the next turn, like Claude's Esc case in §9.6); whether the logo reads well at pill size: M19.
22. Whether the footer's group labels fit; whether the ring follows a `/model` switch inside `agy`; whether `agy -p /usage` stays quick enough to run on every expand and turn end, (running it while an interactive `agy` is mid-turn, and hook stdin in the TUI, were measured fine); whether `/logout` removes the `gemini`/`antigravity` Keychain item (the signed-in check relies on it); whether `agy -p /usage` with a stale or revoked login (item still present) opens the browser: M20.
23. Whether `claude -p /usage` prints the limit lines for Pro, Max and Team plans and for an API-key login (which has no limits: expect the "couldn't read" failure or an error), what a signed-out or rate-limited Claude Code prints, and that no user hooks fire (checked once with `--debug hooks`; the check should be repeated after Claude Code updates): M21.
24. Whether a detached SwiftTerm view keeps up with output and comes back correct at a different size (one SIGWINCH, no garbled screen); memory and CPU with many live sessions (one 0.25 s status timer each); Auto-Open across sessions with real agents (two Claude sessions in one folder, one asking for permission while another is selected); the close question's look on the real glass: M24 (scripted tests passed; the user tested commands, hover, rename, the ⌄ menu, light and dark mode, and the close question).
25. Several pills: real clicks from one pill to another, keyboard focus after one folds and another opens (and after an open pill's last session closes), the real hotkey in each mode over fullscreen apps and with the mouse on a second display, the `poppy` command through `open -a` (running and launching), two pills with Claude sharing usage numbers, quitting from the menu, saved positions across displays, CPU and memory with several pills: M25 (scripted tests passed; the user checked all of these).
26. Dragging (M26): feel of the springs and distances with a real mouse, drags over fullscreen apps and onto a second display (the overlay covers one screen and moves with the mouse), many sessions in one pill after merges, whether the private glass structure (`CABackdropLayer` inside `NSGlassEffectView`) survives macOS updates (the effects turn off if not), Codex hooks with several Codex sessions at once: M26 (scripted tests and screenshots passed; the user tested the drags and approved the look; fullscreen apps and a second display weren't reported on separately).
