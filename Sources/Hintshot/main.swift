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
// `Hintshot --demo <displayID> <steps…>` plays a scripted run on one screen (see DemoRun).
let demo = args.count >= 4 && args[1] == "--demo"
    ? DemoRun(display: CGDirectDisplayID(args[2]) ?? 0, steps: Array(args.dropFirst(3))) : nil
let delegate: NSApplicationDelegate = demo ?? AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
