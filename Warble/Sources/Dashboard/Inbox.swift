import AppKit
import Foundation

/// The Inbox in your notes (Sources/Inbox). Drop documents and emails in it,
/// from your Dock or onto IBM Warble's Today page, and the next update of
/// your notes reads them. "Paste into Inbox" saves whatever you copied:
/// files, links (into Links.md) or text.
enum Inbox {
    enum Problem: LocalizedError {
        case nothingToPaste

        var errorDescription: String? {
            switch self {
            case .nothingToPaste: return "There's nothing to paste. Copy a file, a link or some text first."
            }
        }
    }

    /// Copies files into the Inbox (never moves them), keeping their names
    /// unless a file there already has that name. Returns the names used.
    @discardableResult
    static func add(files: [URL], to inbox: URL) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        var saved: [String] = []
        for file in files {
            let target = uniqueURL(for: file.lastPathComponent, in: inbox)
            try fm.copyItem(at: file, to: target)
            saved.append(target.lastPathComponent)
        }
        return saved
    }

    /// A name that isn't taken yet in the folder: "Notes.pdf", then "Notes 2.pdf", …
    static func uniqueURL(for name: String, in folder: URL) -> URL {
        let fm = FileManager.default
        var url = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }

    /// Adds web links to the "To read" list in the Inbox's Links.md.
    static func add(links: [String], to inbox: URL, now: Date = Date()) throws {
        guard !links.isEmpty else { return }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("Links.md")
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try withLinks(links, in: existing, now: now).write(to: file, atomically: true, encoding: .utf8)
    }

    /// Pure, unit tested: Links.md with the links added at the end of its
    /// "## To read" section (made if it isn't there).
    static func withLinks(_ links: [String], in text: String, now: Date) -> String {
        let added = links.map { "- \($0) (added \(day(now)))" }
        var lines = text.isEmpty ? ["# Links", "", "## To read"] : text.components(separatedBy: "\n")
        if let heading = lines.firstIndex(where: { $0.hasPrefix("## ") && $0.lowercased().contains("to read") }) {
            var end = heading + 1
            while end < lines.count, !lines[end].hasPrefix("## ") { end += 1 }
            var at = end
            while at > heading + 1, lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty { at -= 1 }
            lines.insert(contentsOf: added, at: at)
        } else {
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            lines += ["", "## To read"] + added
        }
        var out = lines.joined(separator: "\n")
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    /// Pure, unit tested: the links, when what you copied is nothing but web links.
    static func onlyLinks(_ text: String) -> [String]? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty, words.allSatisfy({ word in
            let lower = word.lowercased()
            return (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && URL(string: word) != nil
        }) else { return nil }
        return words
    }

    /// Saves what's on the clipboard into the Inbox. Returns what to tell you.
    static func paste(from pasteboard: NSPasteboard = .general, to inbox: URL, now: Date = Date()) throws -> String {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            let names = try add(files: files, to: inbox)
            return names.count == 1 ? "Added \(names[0]) to your Inbox." : "Added \(names.count) files to your Inbox."
        }
        let text = (pasteboard.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let links = onlyLinks(text) {
            try add(links: links, to: inbox, now: now)
            return links.count == 1 ? "Added the link to Links.md in your Inbox."
                                    : "Added \(links.count) links to Links.md in your Inbox."
        }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        if !text.isEmpty {
            let file = uniqueURL(for: "Pasted \(stamp(now)).md", in: inbox)
            try (text + "\n").write(to: file, atomically: true, encoding: .utf8)
            return "Saved what you copied to your Inbox as \(file.lastPathComponent)."
        }
        if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            let file = uniqueURL(for: "Pasted picture \(stamp(now)).png", in: inbox)
            try png.write(to: file, options: .atomic)
            return "Saved the picture to your Inbox."
        }
        throw Problem.nothingToPaste
    }

    /// Opens the Inbox in Finder (making it first if needed).
    static func show(_ inbox: URL) {
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        NSWorkspace.shared.open(inbox)
    }

    /// Shows the Inbox's folder selected in Finder, ready to drag to the Dock.
    static func reveal(_ inbox: URL) {
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([inbox])
    }

    /// "2026-12-04"
    private static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// "2026-12-04 1432"
    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: date)
    }
}
