# Hintshot — Product Requirements Document

Vimium for the whole Mac, working only from screenshots: press a hotkey, every word,
button and icon on the screen gets a short letter code, type it to click there or to
copy text.

- **Repo:** [github.com/Schmedu/hintshot](https://github.com/Schmedu/hintshot), public, MIT (SwiftPM, AppKit, Vision, ScreenCaptureKit)
- **Last updated:** 2026-12-31  ·  history in [§ Changelog](#changelog)
- **Build:** `Scripts/build.sh` → `build/Hintshot.app`, signed with the Developer ID or an Apple Development certificate (stable signature, so Screen Recording / Accessibility grants survive rebuilds); without one it is ad-hoc signed. `SIGN_IDENTITY` picks one (`-` for none). Needs Xcode
- **Test:** `swift test` (hint codes, copy logic, real OCR on a rendered two-column image, session key flows)
- **Try without the screen:** `$(swift build -c release --show-bin-path)/Hintshot --render <in.png> <out.png> [click|copy] [keys]` writes the overlay over a screenshot file and prints when each pass was done and what the keys would do (several screenshots comma-separated = several screens; `HINTSHOT_PASS=quick` stops at the first labels, `HINTSHOT_SCREEN=n` renders another screen)
- **Record a demo:** `Hintshot --demo <displayID> <steps…>` plays a scripted run on one screen without touching the keyboard or the mouse, e.g. `--demo 24 hints wait:0.9 pick:Issues wait:1` (`list` prints the targets; `right:`, `dismiss`, `copy` and `icon:x,y` do the other modes, see `DemoRun.swift`); record that screen with `screencapture -v -D<n>`
- **Run / deploy:** `Scripts/build.sh --install` → copies to `/Applications/Hintshot.app` and relaunches it
- **Bundle id:** `com.schmedu.hintshot` · menu bar only (`LSUIElement`)

---

## Status legend

| Mark | Meaning |
|------|---------|
| ✅ | Seen working |
| 🟡 | Built, not yet verified |
| 🔧 | Works with a known rough edge |
| 💡 | Proposed, not built |

---

## 1. Vision & goals

Homerow, Shortcat and Vimac read the macOS accessibility tree, so they go blind wherever
an app doesn't expose one: canvas apps, games, remote desktops, video.
Hintshot only looks at pixels, so it works on anything that is on screen, and it can copy
text that isn't selectable at all (images, video, PDFs as pictures, screen shares).

**Goals**
- One hotkey, labels on the active screen in about 0.3 s, also when the Mac is busy; one or two keystrokes to act.
- Click anything: text, buttons, icons.
- Copy any visible text by picking its first and last word.
- All on-device (Apple Vision), nothing leaves the Mac.

**Non-goals (for now)**
- Scrolling, typing into fields, multi-display hinting at once.
- Ready-made downloads (notarisation, updates): people build it themselves.

---

## 2. Architecture

| Component | File | Role |
|-----------|------|------|
| Detector | `Sources/HintshotCore/Detector.swift` | Vision OCR → lines (reading order) and words with boxes; phrases (words split at wide gaps); icons (edge blobs that aren't text). Per screen in pixels, then placed into global points and merged across screens |
| ScreenReader | `Sources/HintshotCore/ScreenReader.swift` | Order of reading: a quick pass over every screen (focused one first), then the full pass in the same order; can be cancelled in the middle |
| Hints | `Sources/HintshotCore/Hints.swift` | Vimium's hint-code algorithm, alphabet `sadfjklewcmpgh` |
| CopyText | `Sources/HintshotCore/CopyText.swift` | Text between two words; keeps to the column the two words span; widens to whitespace |
| HintSession | `Sources/HintshotCore/HintSession.swift` | State machine for one overlay: targets, codes, typed keys, modes → actions. Takes readings as they come in; codes that are up never change |
| AppDelegate | `Sources/Hintshot/AppDelegate.swift` | Menu bar item, hotkey, permissions, capture → overlay → action |
| Overlay | `Sources/Hintshot/Overlay.swift` | Non-activating full-screen panel and the Vimium-style drawing |
| Capture | `Sources/Hintshot/Capture.swift` | ScreenCaptureKit screenshots of every display at once, without Hintshot's own windows |
| Input | `Sources/Hintshot/Input.swift` | Synthetic clicks, drags, ⌘C (CGEvent) on a background queue; waits for ⇧/⌥/⌘ to be released; logs to `com.schmedu.hintshot` |
| HotKey | `Sources/Hintshot/HotKey.swift` | Carbon global hotkey (needs no permission) |
| HotKeyCombo | `Sources/HintshotCore/HotKeyCombo.swift` | Reads a hotkey written as text (`opt+shift+space`), refuses ones that would block normal typing |
| KeyTap | `Sources/Hintshot/KeyTap.swift` | Event tap that takes the keys while the hints are up, so focus never leaves the app underneath |
| Toast | `Sources/Hintshot/Toast.swift` | Short message at the bottom of the screen |
| SelfTest | `Sources/Hintshot/SelfTest.swift` | `--render` mode: whole pipeline on an image file |
| DemoRun | `Sources/Hintshot/DemoRun.swift` | `--demo` mode: same capture, detection, codes and overlay on one screen, played from a script; presses the target through Accessibility instead of the real mouse |
| BackgroundClick | `Sources/Hintshot/BackgroundClick.swift` | `--demo` only: a click sent to one app in the background where Accessibility sees nothing to press; a right-click borrows the pointer for a moment, and only when nobody is using the Mac |

Flow: hotkey → screenshots of all displays (~0.1 s) → one overlay per screen → quick pass on
the focused screen: its labels are up (~0.3 s after the key) → quick pass on the other screens (~0.1–0.2 s
each) → full pass per screen (0.3–0.7 s each, several seconds when the Mac is busy): adds the
labels the quick pass missed and brings the text for copying → keys → overlays close, reading
stops → action on the real screen.

**Two passes.** Vision's `.fast` text recognition misreads letters but finds where they are,
and clicking needs nothing more. `.accurate` is about five times slower and was measured at
3.5–17 s for two screens at night while macOS wrote notification summaries (Apple Intelligence);
picking the GPU or CPU for it made no difference. Vision queues the requests of one
process, so a full pass still running would hold up the next quick one: closing cancels it.

**Codes never change.** Each batch of targets (a screen, a pass) gets codes with a beginning
of its own; the first batch leaves up to two first letters (G, H) unused for the later ones.

---

## 3. Features

### 3.1 Hints

| # | Feature | Status |
|---|---------|--------|
| 1 | OCR of every word with its box (Vision, accurate, language auto-detect) | ✅ seen on a Chrome screenshot (163 words) |
| 2 | Phrases: words of a line split at wide gaps (buttons, menu items, links) | ✅ |
| 3 | Icon detection: edge blobs 9–56 pt that aren't text, not touching the screen edge | 🔧 finds toolbar/card icons and checkmarks; can't tell clickable from decorative |
| 4 | Misread ✓ ("V Unlimited…") dropped from the text, ✓ becomes an icon | ✅ |
| 5 | Vimium hint codes: shortest prefix-free codes, first letters spread out | ✅ |
| 7 | Labels from a quick pass, focused screen first; later passes only add labels, codes on screen stay | ✅ live on three screens: 0.38 s right after a restart, then 0.24 and 0.23 s (27 test runs: median 0.28 s, slowest 0.45 s); the old one needed 1.2 s at best just to read two screens |
| 8 | One hint per text: the accurate pass adds none on a phrase that has one (a name in it, a badge), punctuation (`@` `/` `:` `&`) is no icon; an icon the quick pass read as a letter ("○ Inbox" as "O Inbox") gets its own hint beside the text's | ✅ live over MiniTerm on the Dell, and on screenshots of X |
| 6 | Vimium-style yellow labels; typed letters dim, non-matching labels disappear | ✅ |

### 3.2 Click mode (hotkey)

| # | Feature | Status |
|---|---------|--------|
| 1 | Hyper+F (Caps Lock → ⌃⌥⇧⌘ via Karabiner, + F) opens hints on every screen at once; again closes them | 🟡 Hyper+F and all screens new; one screen under the mouse ✅ worked |
| 7 | The screen with the active window (else the mouse's) gets the shortest codes; hints on the others start with G or H and mostly have three letters | 🟡 logic tested |
| 2 | Typing a hint clicks the centre of the target | ✅ |
| 3 | ⇧ on the last letter → right-click; ⌥ → move the mouse there (hover); ⌘ → double-click (waits until ⌘ is let go, so the app sees a plain double-click) | 🟡 |
| 6 | Clicks land like real ones: focus never leaves the app, pointer arrives first, 40 ms between press and release | ✅ System Settings ‹ works first try |
| 4 | Tab switches phrases ↔ single words | 🟡 logic tested |
| 5 | Esc, or clicking anywhere, closes without acting | 🟡 |

### 3.3 Copy mode (V inside the hints)

| # | Feature | Status |
|---|---------|--------|
| 1 | V switches to copy mode: a hint on every word, faint boxes show what was read. Shows "Reading the text…" until the full pass has the screen | 🟡 drawing seen in `--render` |
| 2 | Pick the first word, then the last: the text in between goes to the clipboard | 🟡 logic ✅ (tests + `--render`), live clipboard not yet |
| 3 | Stays in one column: lines beside the selection (other cards) are skipped | ✅ tests + Chrome screenshot |
| 4 | ⏎ after the first word copies just that word; ⌫ un-picks it | 🟡 |
| 7 | Picking the first word narrows the hints to its screen, re-coded shorter | 🟡 logic tested |
| 5 | ⇧ on the last word: drag-select in the real app and ⌘C instead (exact text, no OCR errors) | 🟡 |
| 6 | Toast shows what was copied | 🟡 |

### 3.4 App

| # | Feature | Status |
|---|---------|--------|
| 1 | Menu bar icon: Show Hints, Copy Text, permission status with links to Settings, Open at Login, Quit | 🟡 |
| 2 | Asks for Screen Recording on first launch; Accessibility the first time it has to click | 🟡 |
| 3 | Keys come through an event tap while the hints are up; the overlay never takes focus and lets mouse clicks through (a click closes the hints). Without Accessibility it falls back to a key window | ✅ tap path |
| 4 | Hints close themselves after 60 s without a key press (the tap holds the keyboard) | 🟡 |
| 6 | Another hotkey: `defaults write com.schmedu.hintshot hotkey "opt+shift+space"`, then reopen; one it can't read falls back to Hyper+F with a message | ✅ ⌃⌥⌘9 opened and closed the hints on two screens; the message 🟡 |
| 5 | `--demo`: scripted run on one screen for recordings, leaves keyboard, mouse and focus alone | ✅ recorded on a virtual screen: Chrome and System Settings, 3 hops |

---

## 4. Keys

| Key | Where | Does |
|-----|-------|------|
| Hyper+F (can be changed, § 3.4) | anywhere | open / close the hints. Overlaps two Alfred workflows scoped to one app: NewFile in Finder, TerminalFinder in iTerm2 |
| letters `s a d f j k l e w c m p g h` | hints | type a hint |
| ⇧ / ⌥ / ⌘ + last letter | click mode | right-click / hover / double-click |
| Tab | click mode | phrases ↔ single words |
| V | hints | click mode ↔ copy mode |
| ⏎ | copy mode, first word picked | copy just that word |
| ⇧ + last letter | copy mode | select in the real app + ⌘C |
| ⌫ | hints | delete a typed letter / un-pick the first word |
| Esc | hints | close |

---

## 5. Known issues

- OCR confuses look-alike glyphs (capital I / lowercase l in Helvetica). Use ⇧ copy (select in the app) when exact characters matter.
- Icon detection is a heuristic: it misses low-contrast icons and labels decorative ones.
- Labels can overlap on dense text; typing the first letter thins them out. An icon's label moves left of its text's label, other neighbours can still cover each other. In a terminal on a non-Retina screen a sentence can still be split in two after a comma or colon, each part with its hint.
- Copy mode waits for the full pass: 0.5–1 s after the hints open, several seconds while macOS runs its own on-device AI (notification summaries).
- Virtual displays (agent screens) get hints too; they are read after the focused screen.
- macOS asks again every so often whether Hintshot may keep recording the screen (Sequoia+ behaviour for all screen-capture apps).
- After granting Screen Recording the app may need a quit and reopen before captures work.

---

## 6. Backlog

- 💡 Configurable alphabet; setting the hotkey in the menu instead of with `defaults`.
- 💡 A trained UI-element detector (OmniParser-style) instead of the edge heuristic.
- 💡 Use the accessibility tree where an app has one, screenshots everywhere else.
- 💡 Scroll mode (hint a scroll area, j/k to scroll).
- 💡 Line-then-word picking for very dense text.

---

## 7. Verification owed

- Hyper+F opens and closes the hints; in Finder, check whether Hintshot or Alfred's NewFile gets it.
- With the MacBook and the Dell: labels on both screens, lined up with what they label on the Dell too; the screen with the active window has the two-letter codes; a click on the other screen lands.
- Speed on the real screens: `log show --predicate 'subsystem == "com.schmedu.hintshot"' --last 1d` has "screen N (focus) quick: read 0.xx s, labelled 0.xx s after the key", also at a time when notification summaries run.
- Type a hint: the click lands on the target, on the MacBook screen and on the Dell.
- ⇧ / ⌥ / ⌘ variants do right-click / hover / double-click.
- V → pick two words → the clipboard has the text; ⏎ single word; ⇧ selects in the app and copies.
- Permission prompts: Screen Recording on first launch, Accessibility on first click; the menu shows both as allowed afterwards.
- Open at Login toggles.
- A hotkey Hintshot can't read: the message shows and Hyper+F works.
- An install by someone else from the README (a build from a fresh clone without a certificate works).

---

## Changelog

- 2026-12-31 — Open source: public on GitHub under MIT, with a README for strangers and a demo video (`video/`). The hotkey can be changed; the app builds without a signing certificate.
- 2026-12-31 — `--demo` clicks no longer pick up a ⇧ or ⌘ that someone holds down in another app.
- 2026-12-31 — `--demo` also clicks in apps without Accessibility (seen in Inkscape: Accessibility offers 3 buttons, Hintshot finds over 100), `righticon:x,y` right-clicks an icon.
- 2026-12-31 — No more double hints on the same text: the accurate pass no longer labels pieces of a phrase that already has a hint, `@`, `/`, `:` and `&` no longer count as icons, and an icon's label sits left of its text's label instead of under it.
- 2026-12-31 — `--demo` takes `keys:<seconds>`, the pause between the letters of a code, so viewers can follow.
- 2026-12-31 — `--demo` can right-click, copy (V) and pick icons; copied text never touches the clipboard.
- 2026-12-31 — `--demo` reads in the app's two passes, so recordings show the real speed.
- 2026-12-31 — Hints appear in about 0.3 s instead of 1.3 s and more (up to 17 s while macOS ran its own AI): labels come from a quick pass on the active screen first, the other screens and the accurate pass add theirs without changing a code. Closing the hints stops the reading. The overlay windows are kept and no longer fade in and out; a new one sometimes held up the drawing for half a second. `build.sh --install` only quits the installed app.
- 2026-12-31 — `--demo` mode: plays a scripted run on one screen, for recording a demo while someone works on the others.
- 2026-12-17 — Hints on all screens at once (no more moving the mouse to the right screen); the active window's screen gets the shortest codes; copy mode narrows to the first word's screen.
- 2026-12-17 — Hotkey moved to Hyper+F (was ⌥⇧Space).
- 2026-12-17 — Clicks no longer get lost: keys are read through an event tap so focus never leaves the app (System Settings ‹ needed a second click), ⇧/⌥/⌘ are let go before the click, press and release 40 ms apart.
- 2026-12-17 — First version: menu bar app, ⌥⇧Space hints from a screenshot (OCR words, phrases, icons), click / right-click / hover / double-click, copy mode with column-aware text and select-in-app, `--render` self-test, unit tests.
