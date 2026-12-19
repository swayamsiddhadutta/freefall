import Foundation
import Testing
import FreefallCore
@testable import FreefallClient

private final class FakeLayoutWindow: LayoutWindow {
    var title = "Browser (work)"
    var frame: CGRect? = CGRect(x: 100, y: 100, width: 800, height: 600)
    var resizable = true
    var unavailable = false
    var writes: [CGRect] = []
    var accept = true
    var minimumWidth: CGFloat = 0
    var cell: CGSize?  // Terminal-like: sizes snap down to whole character cells
    var dropMoves = 0  // the first N writes resize but leave the window where it was
    func same(as other: LayoutWindow) -> Bool { self === other }
    func setFrame(_ frame: CGRect) -> Bool {
        writes.append(frame)
        guard accept else { return false }
        var actual = frame
        actual.size.width = max(actual.width, minimumWidth)
        if let cell {
            actual.size.width = (actual.width / cell.width).rounded(.down) * cell.width
            actual.size.height = (actual.height / cell.height).rounded(.down) * cell.height
        }
        if dropMoves > 0, let old = self.frame {
            dropMoves -= 1
            actual.origin = old.origin
        }
        self.frame = actual
        return true
    }
}

@Suite struct WindowLayoutTests {
    let browser = ProcessIdentity(pid: 111, startSec: 1, startUsec: 0)
    let terminal = ProcessIdentity(pid: 222, startSec: 2, startUsec: 0)
    let usable = CGRect(x: 0, y: 25, width: 1501, height: 900)

    private func controller(_ windows: [LayoutWindow]) -> WindowController {
        let c = WindowController()
        c.identity = { pid in pid == browser.pid ? browser : pid == terminal.pid ? terminal : nil }
        c.windows = { _ in windows }
        c.screens = { [.init(bounds: CGRect(x: 0, y: 0, width: 1501, height: 1000), usable: usable)] }
        c.settle = {}
        return c
    }
    private func rows(_ result: ExecOutcome) throws -> [[String: Any]] {
        let text = try #require(result.observed["window_result"])
        let data = try #require(text.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["windows"] as? [[String: Any]])
    }

    @Test func thirdsCoverUsableAreaAndKeepNegativeOrigins() {
        let area = CGRect(x: -1501, y: -500, width: 1501, height: 901)
        let left = WindowLayout.leftThird.frame(in: area)
        let center = WindowLayout.centerThird.frame(in: area)
        let right = WindowLayout.rightThird.frame(in: area)
        #expect(left.minX == area.minX && left.maxX == center.minX)
        #expect(center.maxX == right.minX && right.maxX == area.maxX)
        #expect(left.height == area.height)
        let top = WindowLayout.topThird.frame(in: area)
        let middle = WindowLayout.middleThird.frame(in: area)
        let bottom = WindowLayout.bottomThird.frame(in: area)
        #expect(top.minY == area.minY && top.maxY == middle.minY)
        #expect(middle.maxY == bottom.minY && bottom.maxY == area.maxY)
        #expect(WindowLayout.bottomRight.frame(in: area).maxY == area.maxY)
    }

    @Test func parsersAndGuidePermissions() throws {
        #expect(CommandParser.parse("windows \"Google Chrome\"")?.command == .windows(app: "Google Chrome"))
        for layout in WindowLayout.allCases {
            let cmd = try #require(CommandParser.parse("tile w12 \(layout.rawValue)")?.command)
            #expect(cmd == .tile(window: "w12", layout: layout))
            #expect(cmd.isMutating && !cmd.isGuideSafe && cmd.point == nil)
            var held = HeldState()
            #expect(try EventPlanner.plan(cmd, mapping: nil, held: &held).isEmpty)
        }
        for bad in ["tile w0 left-half", "tile w1 unknown", "tile w1 left-half extra", "windows \"\""] {
            #expect(CommandParser.parse(bad)?.command == nil)
        }
        #expect(Command.windows(app: "Chrome").isGuideSafe)
    }

    @Test func followupAddsTerminalWithoutMovingChromeAndRefsSurviveReordering() throws {
        let a = FakeLayoutWindow(), b = FakeLayoutWindow(), t = FakeLayoutWindow()
        b.title = "Browser (personal)"
        let c = controller([])
        var chrome: [LayoutWindow] = [a, b]
        c.windows = { $0 == browser.pid ? chrome : [t] }
        #expect(try rows(c.list(browser)).map { $0["ref"] as? String } == ["w1", "w2"])
        #expect(c.place("w1", layout: .leftThird, mode: .drive, allowed: { _ in true }).ok)
        #expect(c.place("w2", layout: .centerThird, mode: .background, allowed: { _ in true }).ok)
        chrome = [b, a]  // user changes frontmost window
        let relisted = try rows(c.list(browser))
        #expect(relisted[0]["title"] as? String == a.title)
        #expect(try rows(c.list(terminal))[0]["ref"] as? String == "w3")
        #expect(c.place("w3", layout: .rightThird, mode: .drive, allowed: { _ in true }).ok)
        #expect(a.writes.count == 1 && b.writes.count == 1 && t.writes.count == 1)
        #expect(a.frame == WindowLayout.leftThird.frame(in: usable))
        #expect(b.frame == WindowLayout.centerThird.frame(in: usable))
        #expect(t.frame == WindowLayout.rightThird.frame(in: usable))
    }

    @Test func closedWindowsAndReusedProcessesNeverRetarget() throws {
        let old = FakeLayoutWindow(), new = FakeLayoutWindow()
        let c = controller([old])
        _ = c.list(browser)
        c.windows = { _ in [new] }
        #expect(c.place("w1", layout: .leftHalf, mode: .drive, allowed: { _ in true }).error?.hasPrefix("stale_window") == true)
        #expect(try rows(c.list(browser))[0]["ref"] as? String == "w2")
        c.identity = { _ in ProcessIdentity(pid: browser.pid, startSec: 99, startUsec: 0) }
        #expect(!c.place("w2", layout: .leftHalf, mode: .drive, allowed: { _ in true }).ok)
        #expect(old.writes.isEmpty && new.writes.isEmpty)
    }

    @Test func guideDryRunScopeAndUnresizableWindowsDoNotMove() {
        let w = FakeLayoutWindow(), c = controller([])
        c.windows = { _ in [w] }
        _ = c.list(browser)
        #expect(!c.place("w1", layout: .leftHalf, mode: .guide, allowed: { _ in true }).ok)
        #expect(!c.place("w1", layout: .leftHalf, mode: .drive, allowed: { _ in false }).ok)
        #expect(c.place("w1", layout: .leftHalf, mode: .dryRun, allowed: { _ in true }).ok)
        w.resizable = false
        #expect(c.place("w1", layout: .leftHalf, mode: .drive, allowed: { _ in true }).error == "window_not_resizable")
        w.resizable = true
        w.unavailable = true
        #expect(!c.place("w1", layout: .leftHalf, mode: .drive, allowed: { _ in true }).ok)
        #expect(w.writes.isEmpty)
    }

    @Test func constrainedAndFailedWritesReportFailureWithActualFrame() {
        let w = FakeLayoutWindow(), c = controller([])
        c.windows = { _ in [w] }
        _ = c.list(browser)
        w.minimumWidth = 900
        let constrained = c.place("w1", layout: .leftThird, mode: .drive, allowed: { _ in true })
        #expect(!constrained.ok && constrained.error?.contains("actual") == true)
        #expect(constrained.error?.contains("900") == true)
        w.accept = false
        #expect(!c.place("w1", layout: .rightHalf, mode: .drive, allowed: { _ in true }).ok)
    }

    @Test func cellSizedWindowsCountAsPlacedAndSayTheSizeWasRounded() throws {
        let w = FakeLayoutWindow(), c = controller([])
        w.cell = CGSize(width: 7, height: 17)
        c.windows = { _ in [w] }
        _ = c.list(browser)
        let r = c.place("w1", layout: .topRight, mode: .drive, allowed: { _ in true })
        #expect(r.ok)
        let want = WindowLayout.topRight.frame(in: usable)
        let got = try #require(w.frame)
        #expect(got.origin == want.origin && got.size != want.size)
        #expect(r.observed["window_result"]?.contains("rounded") == true)
        // An exact fit carries no note.
        w.cell = nil
        let exact = c.place("w1", layout: .leftHalf, mode: .drive, allowed: { _ in true })
        #expect(exact.ok && exact.observed["window_result"]?.contains("rounded") == false)
    }

    @Test func aDroppedMoveIsWrittenOnceMore() {
        let w = FakeLayoutWindow(), c = controller([])
        w.dropMoves = 1
        c.windows = { _ in [w] }
        _ = c.list(browser)
        #expect(c.place("w1", layout: .rightThird, mode: .drive, allowed: { _ in true }).ok)
        #expect(w.writes.count == 2 && w.frame == WindowLayout.rightThird.frame(in: usable))
        // Still failing after the second write: reported, not retried forever.
        w.dropMoves = 5
        #expect(!c.place("w1", layout: .leftThird, mode: .drive, allowed: { _ in true }).ok)
        #expect(w.writes.count == 4)
    }

    @Test func screenWithLargestOverlapIsUsed() {
        let w = FakeLayoutWindow(), c = controller([])
        w.frame = CGRect(x: -1000, y: 100, width: 1200, height: 600)
        c.windows = { _ in [w] }
        let other = CGRect(x: -1500, y: 30, width: 1500, height: 870)
        c.screens = { [.init(bounds: CGRect(x: -1500, y: 0, width: 1500, height: 900), usable: other),
                       .init(bounds: CGRect(x: 0, y: 0, width: 1500, height: 900), usable: usable)] }
        _ = c.list(browser)
        #expect(c.place("w1", layout: .bottomThird, mode: .drive, allowed: { _ in true }).ok)
        #expect(w.frame == WindowLayout.bottomThird.frame(in: other))
    }

    @Test func executorChecksCaptureScopeBeforeReadingTitlesOrMoving() {
        let ex = Executor(mode: .drive, targetApp: "Chrome", poster: RecordingPoster())
        let c = controller([FakeLayoutWindow()])
        ex.windowLayout = c
        ex.boundTarget = { browser }
        ex.targetAlive = { _ in true }
        ex.resolveOpen = { .app(path: "/Applications/\($0).app") }
        ex.runningPID = { $0.contains("Chrome") ? browser.pid : terminal.pid }
        var reads = 0
        let w = FakeLayoutWindow()
        c.windows = { _ in reads += 1; return [w] }
        #expect(ex.execute(.windows(app: "Terminal"), mapping: nil).error == "off_target_app")
        #expect(reads == 0)
        #expect(ex.execute(.windows(app: "Chrome"), mapping: nil).ok)
        ex.boundTarget = { terminal }
        #expect(ex.execute(.tile(window: "w1", layout: .leftHalf), mapping: nil).error == "off_target_app")
        #expect(w.writes.isEmpty)
    }
}
