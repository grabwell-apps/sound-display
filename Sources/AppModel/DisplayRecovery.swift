import Foundation
import CoreGraphics
import DisplayCore

// Display recovery (F-15), operation timeouts (Q-27) and waiting for brightness above 100% (Q-20, Q-21).
//
// Every connected display has a saved record of its mode, place in the arrangement, brightness and brightness-group
// membership. While a display is steady the record follows it. When the app changes a display (turns it off, tries a
// new mode) the record is marked "to restore" first, so the old state survives a crash or quit. When a display comes
// back (reconnect, cable, relaunch with a restore still due) it is put back from its record, one part at a time;
// whatever fails is listed as a recovery issue with Retry and Keep Current Mode.

/// Runs work later. The app uses timers; tests use a manual clock, so nothing waits for real.
public struct DisplayScheduler {
    public var now: () -> Date
    public var after: (_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
    public init(now: @escaping () -> Date, after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> ScheduledWork) {
        self.now = now; self.after = after
    }

    public static var timers: DisplayScheduler {
        DisplayScheduler(now: Date.init) { seconds, work in
            let item = ScheduledWork()
            let t = Timer.scheduledTimer(withTimeInterval: max(0, seconds), repeats: false) { _ in
                MainActor.assumeIsolated { if !item.isCancelled { work() } }
            }
            item.onCancel = { t.invalidate() }
            return item
        }
    }
}

public final class ScheduledWork {
    public private(set) var isCancelled = false
    public var onCancel: (() -> Void)?
    public init() {}
    public func cancel() { isCancelled = true; onCancel?(); onCancel = nil }
}

/// What the app saved about one display so it can be put back (F-15).
public struct DisplayRecord: Codable, Equatable, Sendable {
    public struct Mode: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var refreshRate: Double
        public var hiDPI: Bool
        public var isVRR: Bool
        public init(_ m: DisplayMode) {
            width = m.width; height = m.height; pixelWidth = m.pixelWidth; pixelHeight = m.pixelHeight
            refreshRate = m.refreshRate; hiDPI = m.hiDPI; isVRR = m.isVRR
        }
        /// Mode numbers can change across reconnects, so modes are matched by what they are (exact VRR/fixed).
        public func matches(_ m: DisplayMode) -> Bool {
            m.width == width && m.height == height && m.pixelWidth == pixelWidth && m.pixelHeight == pixelHeight
                && m.hiDPI == hiDPI && m.isVRR == isVRR && abs(m.refreshRate - refreshRate) < 0.5
        }
        public var label: String {
            let r = refreshRate.rounded() == refreshRate ? String(Int(refreshRate)) : String(format: "%.2f", refreshRate)
            return "\(width) × \(height)\(hiDPI ? " HiDPI" : "") at \(r) Hz\(isVRR ? " (variable)" : "")"
        }
    }

    public var name: String?
    public var mode: Mode?
    /// Top-left corner in the arrangement (points; the main display is at 0, 0).
    public var x: Double?
    public var y: Double?
    public var level: Double?
    public var inGroup: Bool?
    /// The app changed this display (turned it off, or is trying a new mode, or a restore failed): put it back
    /// when it returns, even after a quit or crash.
    public var restorePending = false
    /// "Keep Current Mode": don't restore it at the next reconnect either.
    public var skipNextRestore = false
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        name = c(.name, nil); mode = c(.mode, nil); x = c(.x, nil); y = c(.y, nil); level = c(.level, nil)
        inGroup = c(.inGroup, nil); restorePending = c(.restorePending, false); skipNextRestore = c(.skipNextRestore, false)
    }
}

/// The records, saved as one JSON blob per display. A record that can't be read is kept byte for byte and never
/// written over (as O-05 does for presets); if the whole store can't be read it's left alone and nothing is saved
/// until the user chooses to start fresh.
final class DisplayRecordStore {
    static let key = "DisplayRecovery"
    private let defaults: UserDefaults
    var records: [String: DisplayRecord] = [:]
    var unreadable: [String: Data] = [:]
    var blocked = false
    /// Tests: replaces the write (return false = it couldn't be saved).
    var writeOverride: (([String: Data]) -> Bool)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        guard let obj = defaults.object(forKey: Self.key) else { return }
        guard let dict = obj as? [String: Data] else { blocked = true; return }
        for (uuid, data) in dict {
            if let r = try? JSONDecoder().decode(DisplayRecord.self, from: data) { records[uuid] = r } else { unreadable[uuid] = data }
        }
    }

    func save() -> Bool {
        guard !blocked else { return false }
        var out = unreadable
        let encoder = JSONEncoder()
        for (uuid, r) in records where unreadable[uuid] == nil {
            guard let d = try? encoder.encode(r) else { return false }
            out[uuid] = d
        }
        if let w = writeOverride { return w(out) }
        defaults.set(out, forKey: Self.key)
        return true
    }

    /// The user's choice: drop what couldn't be read and save from now on.
    func startFresh() { blocked = false; unreadable = [:] }
}

/// One thing that couldn't be put back.
public enum RecoveryProblem: Equatable, Sendable {
    case brightness
    /// The saved place no longer fits next to the other displays, so the current one is kept.
    case positionKept
    case position
    case mode(String)
    case modeGone(String)
    case unreadable
    case timedOut(String)

    public var text: String {
        switch self {
        case .brightness: return "Brightness couldn't be restored."
        case .positionKept: return "Its place in the arrangement was kept: the saved place no longer fits next to the other displays."
        case .position: return "Its place in the arrangement couldn't be restored."
        case .mode(let m): return "The resolution or refresh rate (\(m)) couldn't be restored."
        case .modeGone(let m): return "The display no longer offers \(m), so its resolution and refresh rate weren't restored."
        case .unreadable: return "Its saved settings couldn't be read, so its resolution and place weren't restored. The saved data is left untouched."
        case .timedOut(let what): return "The display operation timed out (\(what))."
        }
    }
}

public struct RecoveryIssue: Equatable, Identifiable, Sendable {
    public var id: String { uuid }
    public var uuid: String
    public var name: String
    public var problems: [RecoveryProblem]
}

public enum DisplayOperationKind: String, Sendable {
    case disconnect, reconnect, mode, arrange
}

/// Brightness above 100% that couldn't be shown yet (Q-20, Q-21).
public enum UpscaleStatus: Equatable, Sendable {
    case waitingForEDR(attempt: Int, retryAt: Date)
    case unavailable(attempt: Int, retryAt: Date)
    case timedOut

    public func text(now: Date) -> String {
        switch self {
        case .waitingForEDR(let n, let at):
            return "Waiting for EDR (attempt \(n)); trying again in about \(max(1, Int(at.timeIntervalSince(now).rounded(.up)))) s."
        case .unavailable(_, let at):
            return "Brighter than 100% is temporarily unavailable; trying again automatically in about \(max(1, Int(at.timeIntervalSince(now).rounded(.up)))) s."
        case .timedOut:
            return "Timed out waiting for HDR, so it's back at 100%. If the display has an HDR switch in System Settings, turn it on and try again."
        }
    }
}

/// A display operation waiting to be seen to happen.
final class PendingDisplayOp {
    let kind: DisplayOperationKind
    let check: () -> Bool
    let finished: (_ timedOut: Bool) -> Void
    var timer: ScheduledWork?
    var started = false
    init(kind: DisplayOperationKind, check: @escaping () -> Bool, finished: @escaping (Bool) -> Void) {
        self.kind = kind; self.check = check; self.finished = finished
    }
}

final class RestoreJob {
    enum Step { case mode, position, brightness, group }
    var steps: [Step] = [.mode, .position, .brightness, .group]
    var problems: [RecoveryProblem] = []
    let record: DisplayRecord?
    let unreadable: Bool
    init(record: DisplayRecord?, unreadable: Bool) { self.record = record; self.unreadable = unreadable }
}

extension DisplayModel {
    /// Q-27: how long a display may take to show a change before the app calls it timed out.
    public static let operationTimeouts: [DisplayOperationKind: TimeInterval] = [.disconnect: 10, .reconnect: 15, .mode: 10, .arrange: 10]
    /// Q-20: while waiting for EDR, look again every 2 s, at most 10 times (about 20 s), then keep 100%.
    public static let edrRetrySeconds: TimeInterval = 2
    public static let edrAttempts = 10
    /// Q-21: temporarily unavailable: try again after 2, 4, 8, then every 15 s while brightness above 100% is wanted.
    public static func unavailableRetrySeconds(attempt: Int) -> TimeInterval { attempt >= 4 ? 15 : pow(2, Double(attempt)) }

    // MARK: Notice

    /// "n / m displays need attention" (m = every display the app lists now, plus any with an issue that is away).
    public var recoverySummary: String? {
        guard !recoveryIssues.isEmpty else { return nil }
        let all = Set(displays.map(\.uuid)).union(disconnected.map(\.uuid)).union(recoveryIssues.keys)
        return "\(recoveryIssues.count) / \(all.count) displays need attention"
    }

    public var sortedIssues: [RecoveryIssue] { recoveryIssues.values.sorted { $0.name < $1.name } }

    /// The saved records couldn't be read at all (left untouched; "Start Fresh" replaces them).
    public var recordsBlocked: Bool { records.blocked }

    /// Why this display's mode controls (resolution, refresh rate, main display, turning off) are locked, if they are.
    public func modeLock(_ uuid: String) -> String? {
        if restoring.contains(uuid) { return "Restoring this display's settings…" }
        switch operations[uuid] {
        case .mode?, .arrange?: return "Switching display mode…"
        case .disconnect?, .reconnect?: return "Changing display connection…"
        case nil: return nil
        }
    }

    // MARK: Retry and keep

    /// "Retry Display Restoration".
    public func retryRestore(_ uuid: String) {
        guard display(uuid) != nil, restoreJobs[uuid] == nil else { return }
        recoveryIssues[uuid] = nil
        beginRestore(uuid)
    }

    /// "Keep Current Mode": the display stays as it is now, and isn't restored at the next reconnect either.
    public func keepCurrent(_ uuid: String) {
        recoveryIssues[uuid] = nil
        records.unreadable[uuid] = nil   // the user's choice replaces what couldn't be read
        if display(uuid) != nil {
            snapshotRecord(uuid, pending: false, skipNext: true)
        } else {
            var r = records.records[uuid] ?? DisplayRecord()
            r.restorePending = false; r.skipNextRestore = true
            records.records[uuid] = r
            saveRecords()
        }
    }

    /// Records that couldn't be read are dropped and saving starts again (the user's choice).
    public func startRecordsFresh() {
        records.startFresh()
        for d in displays { snapshotRecord(d.uuid, force: true) }
        saveRecords()
    }

    public func dismissDisplayMessage() { displayMessage = nil }

    // MARK: Records

    /// A display nothing is happening to: its record follows it.
    func isSteady(_ uuid: String) -> Bool {
        restoreJobs[uuid] == nil && ops[uuid] == nil && pendingMode?.uuid != uuid && recoveryIssues[uuid] == nil
            && records.records[uuid]?.restorePending != true && records.unreadable[uuid] == nil
    }

    /// Writes the display's current state into its record. Returns false only when records can't be saved.
    @discardableResult
    func snapshotRecord(_ uuid: String, pending: Bool? = nil, skipNext: Bool? = nil, force: Bool = false) -> Bool {
        guard let d = display(uuid), records.unreadable[uuid] == nil else { return true }
        let old = records.records[uuid]
        var r = old ?? DisplayRecord()
        r.name = d.name
        if let m = d.currentMode { r.mode = DisplayRecord.Mode(m) }
        r.x = Double(d.bounds.minX); r.y = Double(d.bounds.minY)
        r.level = settings(uuid).level
        r.inGroup = prefs.group.contains(uuid)
        if let pending { r.restorePending = pending }
        if let skipNext { r.skipNextRestore = skipNext }
        guard force || r != old else { return recordsProblem == nil }
        records.records[uuid] = r
        return saveRecords()
    }

    func setRestorePending(_ uuid: String, _ on: Bool) {
        guard var r = records.records[uuid], r.restorePending != on else { return }
        r.restorePending = on
        records.records[uuid] = r
        saveRecords()
    }

    @discardableResult
    func saveRecords() -> Bool {
        let ok = records.save()
        recordsProblem = ok ? nil : records.blocked
            ? "Saved display settings couldn't be read. They're left untouched, and new ones aren't saved, so displays may not come back as they were."
            : "Display recovery records can't be saved, so displays may not come back as they were after being turned off or changed."
        return ok
    }

    func snapshotSteadyDisplays() {
        for d in displays where isSteady(d.uuid) { snapshotRecord(d.uuid) }
    }

    // MARK: Operations (Q-27)

    enum OpStart { case refused, done, waiting }

    /// Runs one display operation. Refused: the system said no. Done: it already shows. Waiting: `finished` is
    /// called later, when a refresh shows it (false) or when its timeout runs out (true).
    func runOp(_ kind: DisplayOperationKind, _ uuid: String, check: @escaping () -> Bool, call: () -> Bool,
               finished: @escaping (_ timedOut: Bool) -> Void) -> OpStart {
        let op = PendingDisplayOp(kind: kind, check: check, finished: finished)
        ops[uuid]?.timer?.cancel()
        ops[uuid] = op
        publishOps()
        inSystemCall += 1
        let ok = call()
        inSystemCall -= 1
        guard ops[uuid] === op else { return .done }
        if !ok { ops[uuid] = nil; publishOps(); return .refused }
        if check() { ops[uuid] = nil; publishOps(); return .done }
        op.started = true
        op.timer = scheduler.after(Self.operationTimeouts[kind] ?? 10) { [weak self, weak op] in
            guard let self, let op, self.ops[uuid] === op else { return }
            self.ops[uuid] = nil
            self.publishOps()
            op.finished(true)
        }
        return .waiting
    }

    func resolveOperations() {
        for (uuid, op) in ops where op.started && op.check() {
            guard ops[uuid] === op else { continue }
            ops[uuid] = nil
            op.timer?.cancel()
            publishOps()
            op.finished(false)
        }
    }

    func publishOps() {
        let now = ops.mapValues(\.kind)
        if now != operations { operations = now }
    }

    // MARK: Restoring

    /// A display came back (reconnect, cable, launch with a restore due).
    func handleReturn(_ uuid: String) {
        if var r = records.records[uuid], r.skipNextRestore {
            r.skipNextRestore = false
            r.restorePending = false
            records.records[uuid] = r
            snapshotRecord(uuid, force: true)
            return
        }
        guard records.records[uuid] != nil || records.unreadable[uuid] != nil else { return }
        beginRestore(uuid)
    }

    func beginRestore(_ uuid: String) {
        guard restoreJobs[uuid] == nil, display(uuid) != nil else { return }
        let unreadable = records.unreadable[uuid] != nil
        let record = records.records[uuid]
        guard record != nil || unreadable else { return }
        restoreJobs[uuid] = RestoreJob(record: record, unreadable: unreadable)
        restoring.insert(uuid)
        advanceRestore(uuid)
    }

    func advanceRestore(_ uuid: String) {
        guard let job = restoreJobs[uuid] else { return }
        while !job.steps.isEmpty {
            guard let d = display(uuid) else { finishRestore(uuid, gone: true); return }
            switch job.steps.removeFirst() {
            case .mode:
                if job.unreadable { job.problems.append(.unreadable); continue }
                guard let want = job.record?.mode else { continue }
                if let c = d.currentMode, want.matches(c) { continue }
                guard let target = d.modes.first(where: want.matches) else { job.problems.append(.modeGone(want.label)); continue }
                let start = runOp(.mode, uuid, check: { [weak self] in self?.display(uuid)?.currentMode.map(want.matches) ?? false },
                                  call: { system.setMode(d.id, target) }) { [weak self] timedOut in
                    if timedOut { self?.restoreJobs[uuid]?.problems.append(.timedOut("\(want.label) didn't take effect")) }
                    self?.advanceRestore(uuid)
                }
                switch start {
                case .refused: job.problems.append(.mode(want.label))
                case .done: break
                case .waiting: return
                }
            case .position:
                guard !job.unreadable, let x = job.record?.x, let y = job.record?.y, !d.isMain, displays.count > 1 else { continue }
                let origin = CGPoint(x: x, y: y)
                if d.bounds.origin == origin { continue }
                guard fits(CGRect(origin: origin, size: d.bounds.size), besides: uuid) else { job.problems.append(.positionKept); continue }
                let start = runOp(.arrange, uuid, check: { [weak self] in self?.display(uuid)?.bounds.origin == origin },
                                  call: { system.setOrigin(d.id, origin) }) { [weak self] timedOut in
                    if timedOut { self?.restoreJobs[uuid]?.problems.append(.timedOut("its place in the arrangement")) }
                    self?.advanceRestore(uuid)
                }
                switch start {
                case .refused: job.problems.append(.position)
                case .done: break
                case .waiting: return
                }
            case .brightness:
                guard let v = settings(uuid).level ?? job.record?.level else { continue }
                if settings(uuid).level == nil { edit(uuid) { $0.level = v } }
                if !apply(d, v) { job.problems.append(.brightness) }
            case .group:
                guard let inGroup = job.record?.inGroup else { continue }
                if inGroup && !prefs.group.contains(uuid) { prefs.group.append(uuid) }
                if !inGroup && prefs.group.contains(uuid) && activeGroup.count > 1 { prefs.group.removeAll { $0 == uuid } }
            }
        }
        finishRestore(uuid)
    }

    func finishRestore(_ uuid: String, gone: Bool = false) {
        guard let job = restoreJobs.removeValue(forKey: uuid) else { return }
        restoring.remove(uuid)
        // Gone mid-way: it's restored again when it comes back.
        guard !gone else { return }
        if job.problems.isEmpty {
            recoveryIssues[uuid] = nil
            if !job.unreadable { snapshotRecord(uuid, pending: false) }
        } else {
            recoveryIssues[uuid] = RecoveryIssue(uuid: uuid, name: name(uuid), problems: job.problems)
            setRestorePending(uuid, true)
        }
    }

    func addIssue(_ uuid: String, _ problem: RecoveryProblem) {
        var issue = recoveryIssues[uuid] ?? RecoveryIssue(uuid: uuid, name: name(uuid), problems: [])
        if !issue.problems.contains(problem) { issue.problems.append(problem) }
        recoveryIssues[uuid] = issue
        setRestorePending(uuid, true)
    }

    /// The saved place fits when it doesn't overlap another display and touches at least one (macOS keeps the
    /// arrangement in one piece).
    func fits(_ rect: CGRect, besides uuid: String) -> Bool {
        let others = displays.filter { $0.uuid != uuid }.map(\.bounds)
        guard !others.isEmpty else { return true }
        if others.contains(where: { $0.intersection(rect).width > 0.5 && $0.intersection(rect).height > 0.5 }) { return false }
        return others.contains { $0.insetBy(dx: -1, dy: -1).intersects(rect) }
    }

    // MARK: Brightness above 100% (Q-20, Q-21)

    /// Applies brightness above 100%, or waits for the screen to allow it. `level` is the user's level (> 1).
    func applyUpscale(_ d: DisplayInfo, factor: Double, level: Double, fromRetry: Bool = false) {
        let uuid = d.uuid
        guard level > 1, factor > 1.0001 || settings(uuid).upscale else {
            clearUpscaleStatus(uuid)
            system.setUpscale(d.id, max(1, factor), technique: prefs.technique)
            return
        }
        // A retry is already due: it applies the latest level.
        if !fromRetry, upscaleRetry[uuid] != nil { return }
        switch system.upscaleReadiness(d.id, technique: prefs.technique) {
        case .ready:
            var display = d, f = factor
            if d.maxUpscale <= 1.01 {
                // It reported no headroom when last listed: read the list again.
                displays = system.displays()
                guard let fresh = self.display(uuid), fresh.maxUpscale > 1.01 else { scheduleUpscaleRetry(uuid, unavailable: false); return }
                display = fresh
                f = Self.split(level: level, control: fresh.control, extraDim: prefs.extraDim, maxUpscale: fresh.maxUpscale).upscale
            }
            system.setUpscale(display.id, f, technique: prefs.technique)
            // The Metal overlay asks the screen for its extended range; it may not have it yet.
            if system.upscaleReadiness(display.id, technique: prefs.technique) == .waitingForEDR {
                scheduleUpscaleRetry(uuid, unavailable: false)
            } else {
                clearUpscaleStatus(uuid)
            }
        case .waitingForEDR:
            scheduleUpscaleRetry(uuid, unavailable: false)
        case .unavailable:
            system.setUpscale(d.id, 1, technique: prefs.technique)
            scheduleUpscaleRetry(uuid, unavailable: true)
        }
    }

    func scheduleUpscaleRetry(_ uuid: String, unavailable: Bool) {
        let attempt: Int
        switch upscaleStatus[uuid] {
        case .waitingForEDR(let n, _)? where !unavailable: attempt = n + 1
        case .unavailable(let n, _)? where unavailable: attempt = n + 1
        default: attempt = 1
        }
        if !unavailable && attempt > Self.edrAttempts { upscaleTimedOut(uuid); return }
        let delay = unavailable ? Self.unavailableRetrySeconds(attempt: attempt) : Self.edrRetrySeconds
        let at = scheduler.now().addingTimeInterval(delay)
        upscaleStatus[uuid] = unavailable ? .unavailable(attempt: attempt, retryAt: at) : .waitingForEDR(attempt: attempt, retryAt: at)
        upscaleRetry[uuid]?.cancel()
        upscaleRetry[uuid] = scheduler.after(delay) { [weak self] in
            guard let self else { return }
            self.upscaleRetry[uuid] = nil
            guard let d = self.display(uuid) else { self.upscaleStatus[uuid] = nil; return }
            let v = self.level(uuid)
            let f = Self.split(level: v, control: d.control, extraDim: self.prefs.extraDim, maxUpscale: d.maxUpscale).upscale
            self.applyUpscale(d, factor: f, level: v, fromRetry: true)
        }
    }

    func upscaleTimedOut(_ uuid: String) {
        upscaleRetry[uuid]?.cancel(); upscaleRetry[uuid] = nil
        // Standard brightness is kept.
        edit(uuid) { $0.level = 1 }
        if let d = display(uuid) { system.setUpscale(d.id, 1, technique: prefs.technique) }
        upscaleStatus[uuid] = .timedOut
    }

    func clearUpscaleStatus(_ uuid: String) {
        upscaleRetry[uuid]?.cancel(); upscaleRetry[uuid] = nil
        if upscaleStatus[uuid] != nil { upscaleStatus[uuid] = nil }
    }
}
