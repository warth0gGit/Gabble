import AppKit

/// Some people drag the downloaded disk image itself into Applications, then run
/// IBM Warble straight off the mounted disk. Permissions granted to that copy are
/// lost as soon as the disk is ejected, so say so plainly and show the fix.
@MainActor
enum InstallLocationCheck {
    private static var shown = false

    static func warnIfNeeded() {
        guard !shown, !TestRun.isActive else { return }
        let path = Bundle.main.bundlePath
        let inApplications = path.hasPrefix("/Applications/")
            || path.hasPrefix(NSHomeDirectory() + "/Applications/")
        guard !inApplications else { return }
        shown = true

        let fromDisk = path.hasPrefix("/Volumes/")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move IBM Warble into Applications"
        alert.informativeText = fromDisk
            ? "IBM Warble is running from the install disk, so it will stop working when the disk is ejected.\n\n1. Quit IBM Warble.\n2. In the IBM Warble disk window, drag the IBM Warble icon (not the .dmg file) onto the Applications folder.\n3. Eject the disk, then open IBM Warble from Applications."
            : "IBM Warble is running from \(path), not from Applications. Your Mac's permissions only stick to the copy in Applications.\n\n1. Quit IBM Warble.\n2. Drag it into the Applications folder.\n3. Open it from there."
        alert.addButton(withTitle: "Show Applications Folder")
        alert.addButton(withTitle: "Quit IBM Warble")
        alert.addButton(withTitle: "Continue Anyway")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
        case .alertSecondButtonReturn:
            NSApp.terminate(nil)
        default:
            break
        }
    }
}
