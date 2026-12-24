import Foundation
import Combine

/// Diagnostic Mode (O-01, O-04, Q-24): while it records, device, routing and display events are written to a log on
/// this Mac (never sound or screen content). "Mark Problem Time" stamps the moment something goes wrong, so the log
/// points to it. Stopping deletes the log.
@MainActor
public final class DiagnosticLog: ObservableObject {
    public let url: URL
    private let defaults: UserDefaults
    private let now: () -> Date
    @Published public private(set) var isRecording: Bool
    /// The last "Mark Problem Time".
    @Published public private(set) var lastMark: Date?
    /// "Problem time marked", shown for a moment after a mark.
    @Published public var markMessage: String?

    public init(directory: URL, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        url = directory.appendingPathComponent("diagnostics.log")
        self.defaults = defaults
        self.now = now
        isRecording = defaults.bool(forKey: "Diagnostics")
        lastMark = defaults.object(forKey: "DiagnosticsLastMark") as? Date
    }

    public func start() {
        guard !isRecording else { return }
        isRecording = true
        defaults.set(true, forKey: "Diagnostics")
        log("Diagnostic Mode started")
    }

    /// "Stop and Delete Logs": recording ends and the log and marks are removed from this Mac.
    public func stopAndDelete() {
        isRecording = false
        defaults.set(false, forKey: "Diagnostics")
        try? FileManager.default.removeItem(at: url)
        lastMark = nil
        markMessage = nil
        defaults.removeObject(forKey: "DiagnosticsLastMark")
    }

    /// The ten-click gesture on the About icon (O-01) switches recording on or off.
    public func toggle() { isRecording ? stopAndDelete() : start() }

    public func log(_ line: String) {
        guard isRecording else { return }
        let text = "\(Self.stamp(now())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            // The folder is made only when there's something to write.
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// "Mark Problem Time" (O-04). Only while recording; returns false otherwise.
    @discardableResult public func markProblem() -> Bool {
        guard isRecording else { return false }
        let t = now()
        log("==== PROBLEM TIME MARKED ====")
        lastMark = t
        defaults.set(t, forKey: "DiagnosticsLastMark")
        markMessage = "Problem time marked"
        return true
    }

    /// "Last mark: 14:03:12" (with the day when it isn't today).
    public func lastMarkLine(calendar: Calendar = .current) -> String? {
        guard let m = lastMark else { return nil }
        let f = DateFormatter()
        f.dateFormat = calendar.isDate(m, inSameDayAs: now()) ? "HH:mm:ss" : "d MMM, HH:mm:ss"
        return "Last mark: \(f.string(from: m)) (in the log)"
    }

    public var contents: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    static func stamp(_ d: Date) -> String {
        ISO8601DateFormatter.string(from: d, timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
    }
}
