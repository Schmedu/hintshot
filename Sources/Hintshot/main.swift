import AppKit
import HintshotCore

// `Hintshot --render <in.png> <out.png> [click|copy] [keys]` runs the whole pipeline on a
// screenshot file and writes the overlay as it would look, without touching the screen.
// Keys: letters as typed (UPPERCASE = with ⇧), \t Tab, \r Enter, \b Backspace.
let args = CommandLine.arguments
if args.count >= 4, args[1] == "--render" {
    exit(SelfTest.run(input: args[2], output: args[3],
                      mode: args.count > 4 && args[4] == "copy" ? .copy : .click,
                      keys: args.count > 5 ? args[5] : ""))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
