import Cocoa

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
