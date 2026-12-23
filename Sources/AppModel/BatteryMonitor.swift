import Foundation

/// Battery levels of Bluetooth headphones and speakers, as macOS's System Information reports them.
/// Checked in the background at most every few minutes (and when asked), at low priority.
@MainActor
public final class BatteryMonitor: ObservableObject {
    /// Device name → short text such as "80%" or "L 80% R 75% Case 40%".
    @Published public private(set) var levels: [String: String] = [:]
    private var lastRun = Date.distantPast
    private var running = false
    public init() {}

    public func refresh(force: Bool = false) {
        guard !running, force || Date().timeIntervalSince(lastRun) > 180 else { return }
        running = true
        lastRun = Date()
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            var result: [String: String] = [:]
            if (try? p.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                result = BatteryMonitor.parse(data)
            }
            DispatchQueue.main.async { [weak self] in self?.levels = result; self?.running = false }
        }
    }

    nonisolated static func parse(_ data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for section in sections {
            for key in ["device_connected", "device_title"] {
                guard let list = section[key] as? [[String: Any]] else { continue }
                for entry in list {
                    for (name, value) in entry {
                        guard let info = value as? [String: Any] else { continue }
                        var parts: [String] = []
                        if let m = info["device_batteryLevelMain"] as? String { parts.append(m) }
                        if let l = info["device_batteryLevelLeft"] as? String { parts.append("L \(l)") }
                        if let r = info["device_batteryLevelRight"] as? String { parts.append("R \(r)") }
                        if let c = info["device_batteryLevelCase"] as? String { parts.append("Case \(c)") }
                        if !parts.isEmpty { out[name] = parts.joined(separator: " ") }
                    }
                }
            }
        }
        return out
    }
}
