import Foundation
import Testing
@testable import FreefallCore

/// `open "name"`: the line instant commands send for "open Safari" and
/// "open the Downloads folder" (src/freefall/instant.py).
@Suite struct OpenCommandTests {
    @Test func parses() throws {
        #expect(CommandParser.parse("open \"Safari\"")?.command == .open(target: "Safari"))
        #expect(CommandParser.parse("open \"~/Projects\"")?.command == .open(target: "~/Projects"))
        #expect(CommandParser.parse("open \"\"")?.command == nil)
        #expect(CommandParser.parse("Open the app and click Send") == nil)  // prose
        let c = Command.open(target: "Safari")
        #expect(c.verb == "open" && c.isMutating && c.point == nil)
        var held = HeldState()
        #expect(try EventPlanner.plan(c, mapping: nil, held: &held).isEmpty)  // no input events
    }

    let home = "/Homes/me"
    let folders: Set<String> = ["/Homes/me", "/Homes/me/Downloads", "/Homes/me/Desktop", "/Homes/me/Projects", "/Applications"]
    let apps: [String: [String]] = [
        "/Applications": ["Safari.app", "Visual Studio Code.app", "Notes.txt"],
        "/System/Applications": ["System Settings.app", "Notes.app"],
        "/System/Applications/Utilities": ["Terminal.app"],
    ]

    func resolve(_ name: String) -> OpenTarget? {
        OpenTarget.resolve(name, home: home, isFolder: { folders.contains($0) }, list: { apps[$0] ?? [] })
    }

    @Test func resolvesFoldersAndApps() {
        #expect(resolve("downloads") == .folder(path: "/Homes/me/Downloads"))
        #expect(resolve("Desktop") == .folder(path: "/Homes/me/Desktop"))
        #expect(resolve("home") == .folder(path: "/Homes/me"))
        #expect(resolve("applications") == .folder(path: "/Applications"))
        #expect(resolve("~/Projects") == .folder(path: "/Homes/me/Projects"))
        #expect(resolve("~") == .folder(path: "/Homes/me"))
        #expect(resolve("safari") == .app(path: "/Applications/Safari.app"))
        #expect(resolve("visual studio code") == .app(path: "/Applications/Visual Studio Code.app"))
        #expect(resolve("System Settings") == .app(path: "/System/Applications/System Settings.app"))
        #expect(resolve("terminal.app") == .app(path: "/System/Applications/Utilities/Terminal.app"))
        #expect(resolve("Notes") == .app(path: "/System/Applications/Notes.app"))  // never Notes.txt
    }

    @Test func refusesFilesMissingThingsAndTraversal() {
        #expect(resolve("Nonexistent") == nil)
        #expect(resolve("") == nil)
        #expect(resolve("~/Projects/../../../etc") == nil)  // standardized, not a known folder
        #expect(resolve("/etc/passwd") == nil)  // only plain folders, never files
        #expect(resolve("~/Downloads/../Desktop") == .folder(path: "/Homes/me/Desktop"))
        #expect(resolve("Utilities/Terminal") == nil)  // app names have no slash
        #expect(resolve("~someone") == nil)
    }

    /// A short spoken name opens the one installed app that holds its words
    /// (Live mode said "Chrome" and clicked Brave's look-alike Dock icon).
    @Test func shortNamesOpenTheOneAppThatMatches() {
        let installed: [String: [String]] = [
            "/Applications": ["Google Chrome.app", "Brave Browser.app", "Claude.app", "Claude Code URL Handler.app",
                              "Visual Studio Code.app", "ChatGPT.app", "ChatGPT Atlas.app", "DB Browser for SQLite.app"],
            "/System/Applications": ["Music.app", "Mail.app"],
        ]
        func open(_ name: String) -> OpenTarget? {
            OpenTarget.resolve(name, home: home, isFolder: { _ in false }, list: { installed[$0] ?? [] })
        }
        #expect(open("chrome") == .app(path: "/Applications/Google Chrome.app"))
        #expect(open("Chrome") == .app(path: "/Applications/Google Chrome.app"))
        #expect(open("brave") == .app(path: "/Applications/Brave Browser.app"))
        #expect(open("sqlite") == .app(path: "/Applications/DB Browser for SQLite.app"))
        #expect(open("mail") == .app(path: "/System/Applications/Mail.app"))
        // An exact name wins over longer names that also hold the word.
        #expect(open("claude") == .app(path: "/Applications/Claude.app"))
        #expect(open("ChatGPT") == .app(path: "/Applications/ChatGPT.app"))
        // Two different apps hold the word: open nothing rather than guess.
        #expect(open("code") == nil)
        // Words must be whole: "chrom" and "rave" are no match.
        #expect(open("chrom") == nil)
        #expect(open("rave") == nil)
        #expect(open("!!") == nil)
    }
}
