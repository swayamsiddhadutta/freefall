import AppKit
import ApplicationServices
import FreefallCore

/// Replaceable at the AX boundary: tests never move real windows.
protocol LayoutWindow: AnyObject {
    func same(as other: LayoutWindow) -> Bool
    var title: String { get }
    var frame: CGRect? { get }
    var resizable: Bool { get }
    var unavailable: Bool { get }
    func setFrame(_ frame: CGRect) -> Bool
}

private final class AXLayoutWindow: LayoutWindow {
    let node: AXNode
    init(_ node: AXNode) { self.node = node }
    func same(as other: LayoutWindow) -> Bool {
        guard let other = other as? AXLayoutWindow else { return false }
        return CFEqual(node.element, other.node.element)
    }
    var title: String { node.title }
    var frame: CGRect? { node.frame }
    var resizable: Bool { node.isSettable(kAXPositionAttribute) && node.isSettable(kAXSizeAttribute) }
    var unavailable: Bool {
        (node.attr(kAXMinimizedAttribute) as? Bool) == true || (node.attr("AXFullScreen") as? Bool) == true
    }
    func setFrame(_ frame: CGRect) -> Bool {
        var size = frame.size, position = frame.origin
        guard let s = AXValueCreate(.cgSize, &size), let p = AXValueCreate(.cgPoint, &position) else { return false }
        // Shrink first so moving a large window does not get clamped at the
        // screen edge. Apps may constrain size again after the position write.
        guard node.set(kAXSizeAttribute, s), node.set(kAXPositionAttribute, p) else { return false }
        return node.set(kAXSizeAttribute, s)
    }
}

final class WindowController {
    struct Screen {
        let bounds: CGRect
        let usable: CGRect
    }
    private struct Entry {
        let process: ProcessIdentity
        let window: LayoutWindow
    }
    private var entries: [String: Entry] = [:]
    private var nextID = 1
    var identity: (pid_t) -> ProcessIdentity? = { ProcessIdentity.of($0) }
    var windows: (pid_t) -> [LayoutWindow] = { pid in
        AXNode.application(pid: pid).windows.filter {
            $0.role == "AXWindow" && $0.subrole == "AXStandardWindow"
        }.map(AXLayoutWindow.init)
    }
    var screens: () -> [Screen] = {
        let read = {
            let height = CGDisplayBounds(CGMainDisplayID()).height
            return NSScreen.screens.map { s in
                func quartz(_ r: CGRect) -> CGRect {
                    CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
                }
                return Screen(bounds: quartz(s.frame), usable: quartz(s.visibleFrame))
            }
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }
    var settle: () -> Void = { Thread.sleep(forTimeInterval: 0.05) }
    /// How far a placed window's size may differ from its slot (about one
    /// Terminal character cell); its corner must still be within 2 points.
    static let sizeSlack: CGFloat = 20

    private func fail(_ reason: String) -> ExecOutcome {
        ExecOutcome(ok: false, error: reason, via: "ax-window")
    }
    private func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }
    private func coordinates(_ frame: CGRect) -> [Double] {
        [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
    }
    private func valid(_ frame: CGRect) -> Bool {
        coordinates(frame).allSatisfy(\.isFinite) && frame.width > 0 && frame.height > 0
    }
    private func screen(for frame: CGRect) -> Screen? {
        var best: Screen?
        var area: CGFloat = 0
        for screen in screens() where valid(screen.bounds) && valid(screen.usable) {
            let overlap = frame.intersection(screen.bounds)
            let size = overlap.isNull ? 0 : overlap.width * overlap.height
            if size > area { best = screen; area = size }
        }
        return best
    }

    func list(_ process: ProcessIdentity) -> ExecOutcome {
        guard identity(process.pid) == process else { return fail("window_app_not_running") }
        let current = windows(process.pid)
        guard current.count <= 32 else { return fail("too_many_windows: at most 32 per app") }
        // Closed windows and exited processes lose their bindings. IDs are
        // never recycled, even when an app launches again with the same pid.
        entries = entries.filter { _, e in
            identity(e.process.pid) == e.process &&
                (e.process != process || current.contains { $0.same(as: e.window) })
        }
        guard entries.count + current.count <= 256 else { return fail("too_many_window_references") }
        var rows: [[String: Any]] = []
        for window in current {
            guard let frame = window.frame, valid(frame) else { continue }
            let ref: String
            if let old = entries.first(where: { $0.value.process == process && window.same(as: $0.value.window) }) {
                ref = old.key
            } else {
                ref = "w\(nextID)"
                nextID += 1
                entries[ref] = Entry(process: process, window: window)
            }
            var row: [String: Any] = ["ref": ref, "title": String(window.title.prefix(160)), "frame": coordinates(frame),
                                      "resizable": window.resizable, "unavailable": window.unavailable]
            if let screen = screen(for: frame) { row["usable_screen"] = coordinates(screen.usable) }
            rows.append(row)
        }
        // Stable order as well as stable names: AX front-to-back order changes
        // when the user clicks a different window.
        rows.sort { Int(($0["ref"] as! String).dropFirst())! < Int(($1["ref"] as! String).dropFirst())! }
        return ExecOutcome(ok: true, via: "ax-window", observed: ["window_result": json(["windows": rows])])
    }

    func place(_ ref: String, layout: WindowLayout, mode: InputMode,
               allowed: (ProcessIdentity) -> Bool) -> ExecOutcome {
        guard mode != .guide else { return fail("guide_mode: Guide never acts") }
        guard let entry = entries[ref], identity(entry.process.pid) == entry.process,
              let window = windows(entry.process.pid).first(where: { $0.same(as: entry.window) }) else {
            entries.removeValue(forKey: ref)
            return fail("stale_window: list the app's windows again")
        }
        guard allowed(entry.process) else { return fail("off_target_app") }
        guard !window.unavailable else { return fail("window_unavailable: exit full screen or unminimize first") }
        guard window.resizable else { return fail("window_not_resizable") }
        guard let before = window.frame, valid(before), let display = screen(for: before) else {
            return fail("window_screen_unavailable")
        }
        let desired = layout.frame(in: display.usable)
        if mode == .dryRun {
            return ExecOutcome(ok: true, via: "dry-run", observed: ["window_result": json([
                "ref": ref, "simulated": true, "requested": coordinates(desired), "actual": coordinates(before),
            ])])
        }
        // Recheck the process/capture binding immediately before changing it.
        guard identity(entry.process.pid) == entry.process, allowed(entry.process) else { return fail("stale_window") }
        var written = window.setFrame(desired)
        var actual = window.frame
        func matches(_ f: CGRect?) -> Bool {
            guard let f, valid(f) else { return false }
            return zip(coordinates(f), coordinates(desired)).allSatisfy { abs($0 - $1) <= 2 }
        }
        // Apps like Terminal size windows in whole character cells, so the
        // window lands on the slot's corner a few points short of or past its
        // size. That is placed, not refused.
        func placed(_ f: CGRect?) -> Bool {
            guard let f, valid(f) else { return false }
            return abs(f.minX - desired.minX) <= 2 && abs(f.minY - desired.minY) <= 2
                && abs(f.width - desired.width) <= Self.sizeSlack && abs(f.height - desired.height) <= Self.sizeSlack
        }
        func settleUntilMatched() {
            for _ in 0..<5 where !matches(actual) {
                settle()
                actual = window.frame
            }
        }
        if written {
            settleUntilMatched()
            // An app busy with the first resize can drop the move: write once more.
            if !placed(actual), window.setFrame(desired) {
                actual = window.frame
                settleUntilMatched()
            } else if !placed(actual) {
                written = false
            }
        }
        var result: [String: Any] = ["ref": ref, "layout": layout.rawValue, "requested": coordinates(desired)]
        if let actual, valid(actual) { result["actual"] = coordinates(actual) }
        if written, !matches(actual), placed(actual) { result["note"] = "placed; the app rounded the window's size" }
        let detail = json(result)
        guard written && placed(actual) else {
            return fail("window_layout_failed: the window did not reach the slot; \(detail)")
        }
        return ExecOutcome(ok: true, via: "ax-window", observed: ["window_result": detail])
    }
}
