# Hintshot

Click anything on your Mac by typing two letters. Press a hotkey, and every word, button
and icon on the screen gets a short code. Type it and Hintshot clicks there, right-clicks,
or copies the text. Basically Vimium for the whole Mac.

![Hintshot in action: a file is picked in Finder, a password copied out of a photo, a right-click, then a drawing selected and flipped in Inkscape](video/hintshot-demo.gif)

The folder in the demo is made up. Full-size video: [video/hintshot-demo.mp4](video/hintshot-demo.mp4).

## Why screenshots

Most tools of this kind ask macOS Accessibility what is on the screen, so they depend on
what each app reports there. Hintshot only looks at a screenshot. If you can see it, it
can get a code:

- **Apps that report almost nothing.** Inkscape offers Accessibility three window buttons.
  Hintshot finds over 100 targets in it.
- **Text you can't select.** Words in photos, videos, scanned PDFs and screen shares can be
  copied like any other text.

The reading is done by Apple's Vision framework on your Mac. Hintshot has no network code,
keeps no screenshots and has no dependencies.

## Keys

| Key | Action |
|-----|--------|
| `Hyper`+`F` (`⌃⌥⇧⌘F`) | show / hide the codes, on all screens ([change it](#change-the-hotkey)) |
| the letters of a code | click there |
| `⇧` + last letter | right-click |
| `⌥` + last letter | move the mouse there (hover) |
| `⌘` + last letter | double-click |
| `Tab` | a code for each phrase ↔ for each word |
| `V` | copy mode: type the code of the first word, then of the last |
| `↵` in copy mode | copy only the word you picked |
| `⇧` + last letter in copy mode | select the text in the app itself and press `⌘C` |
| `⌫` | take back a letter, or the first word |
| `Esc`, or a mouse click | close |

The screen with the active window gets the shortest codes.

## Before you install

- **macOS 14 or later.** Built and used on macOS 26 with Apple silicon; older versions and
  Intel Macs are not tested.
- **Xcode 16 or later** (free in the App Store). There is no ready-made download: you build
  the app yourself with one command, which takes about a minute.

## Install

1. Get the code and build it:

   ```sh
   git clone https://github.com/Schmedu/hintshot.git
   cd hintshot
   Scripts/build.sh --install
   ```

   This puts `Hintshot.app` into `/Applications` and starts it. It lives in the menu bar.
2. macOS asks for **Screen Recording**: allow it, then quit and reopen Hintshot. It needs
   this to take the screenshot.
3. Press `⌃⌥⇧⌘F` and type a code. The first time, macOS asks for **Accessibility**: allow
   it. It needs this to click for you and to read your keys while the codes are up.
4. Optional: menu bar icon → **Open at Login**.

**Update:** `git pull`, then `Scripts/build.sh --install` again.

**If macOS keeps asking for the permissions:** without a signing certificate, every build
looks like a new app to macOS. Create a free one (Xcode → Settings → Accounts → add your
Apple ID → Manage Certificates → + → Apple Development) and build again. To clear the old
entries:

```sh
tccutil reset ScreenCapture com.schmedu.hintshot
tccutil reset Accessibility com.schmedu.hintshot
```

**Remove:** quit Hintshot, delete it from `/Applications` and run the two lines above.

## Change the hotkey

```sh
defaults write com.schmedu.hintshot hotkey "opt+shift+space"
```

Then quit and reopen Hintshot. Use `ctrl`, `opt`, `shift`, `cmd` or `hyper` (all four) with
a letter, a digit, `space`, `tab`, `return`, or `f1` to `f20`. Letters go by their place on
a US keyboard. `defaults delete com.schmedu.hintshot hotkey` brings back the default.

`Hyper` is one key that presses all four modifiers. With
[Karabiner-Elements](https://karabiner-elements.pqrs.org) you can put it on Caps Lock.

## How it works

1. The hotkey takes a screenshot of every screen.
2. A quick pass of Vision's text recognition finds where the words are. That is enough for
   clicking, so the codes are up about 0.3 seconds after the key press.
3. An accurate pass follows. It adds what the quick one missed and reads the text for
   copying. Codes that are already on the screen never change.
4. Icons are found as small shapes with clear edges that aren't text.

The codes are made the way Vimium makes them: as short as possible, and none is the
beginning of another.

## Known limits

- Icons are found by a rule of thumb. Faint ones are missed, and decoration sometimes gets
  a code too.
- Text recognition mixes up look-alikes such as `I` and `l`. When every character counts,
  use `⇧` in copy mode, which lets the app copy its own text.
- Copy mode has to wait for the accurate pass: usually up to a second, longer when the Mac
  is busy.
- On crowded screens codes can cover each other. Typing the first letter thins them out.
- No scrolling yet.

## Development

`swift test` runs the tests. `--render` draws the codes onto a screenshot file and `--demo`
plays a scripted run, which is how the video was made. Architecture, status of every
feature and the backlog: [PRD.md](PRD.md).

## License

[MIT](LICENSE)
