import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

#if VERIFY
    do {
        try verifyPanel()
    } catch {
        print("FAILED", error)
        exit(1)
    }
#else
    let panel = PanelController()
    app.delegate = panel
    withExtendedLifetime(panel) { app.run() }
#endif
