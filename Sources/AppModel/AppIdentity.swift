import AppKit
import SoundCore

/// An app as the per-app list shows it.
public struct AppIdentity: Equatable, Sendable {
    public var bundleID: String
    public var name: String
    public var pid: Int32
    public init(bundleID: String, name: String, pid: Int32) { self.bundleID = bundleID; self.name = name; self.pid = pid }
}

/// Works out which app a sound process belongs to (browser helpers and WebKit processes count as their app).
public protocol AppResolver {
    func app(for process: AudioProcess) -> AppIdentity?
    func icon(for bundleID: String) -> NSImage?
}

public final class SystemAppResolver: AppResolver {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private let responsible: Responsible? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: Responsible.self)
    }()
    private var cache: [Int32: AppIdentity?] = [:]

    public init() {}

    public func app(for process: AudioProcess) -> AppIdentity? {
        if let hit = cache[process.pid] { return hit }
        var result: AppIdentity?
        let pids = [responsible?(process.pid) ?? process.pid, process.pid]
        for pid in pids where pid > 0 {
            if let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier, app.activationPolicy != .prohibited {
                result = AppIdentity(bundleID: id, name: app.localizedName ?? id, pid: pid); break
            }
        }
        if result == nil, !process.bundleID.isEmpty {
            // A helper: use the running app whose id starts its own (com.google.Chrome.helper → com.google.Chrome).
            let parent = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && process.bundleID.hasPrefix(($0.bundleIdentifier ?? "\u{0}") + ".") }
                .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
            if let p = parent, let id = p.bundleIdentifier {
                result = AppIdentity(bundleID: id, name: p.localizedName ?? id, pid: p.processIdentifier)
            } else {
                result = AppIdentity(bundleID: process.bundleID, name: process.bundleID.split(separator: ".").last.map(String.init) ?? process.bundleID, pid: process.pid)
            }
        }
        cache[process.pid] = result
        if cache.count > 500 { cache.removeAll() }
        return result
    }

    public func icon(for bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// Fixed answers for tests.
public final class FakeAppResolver: AppResolver {
    public var apps: [Int32: AppIdentity]
    public init(_ apps: [Int32: AppIdentity] = [:]) { self.apps = apps }
    public func app(for process: AudioProcess) -> AppIdentity? {
        apps[process.pid] ?? AppIdentity(bundleID: process.bundleID, name: process.bundleID, pid: process.pid)
    }
    public func icon(for bundleID: String) -> NSImage? { nil }
}
