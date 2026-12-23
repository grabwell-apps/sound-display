import Foundation

/// The "System Audio Recording" permission that per-app sound, multi-speaker effects and Input Mix need.
/// macOS has no public call to check or ask for it, so this uses the TCC functions System Settings itself uses,
/// looked up at run time; if they are missing, it reports "unknown" and the first tap simply triggers macOS's prompt.
public enum AudioCapturePermission {
    public enum State: String, Sendable { case granted, denied, unknown }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    public static var state: State {
        guard let h = handle, let sym = dlsym(h, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows macOS's prompt (only the first time; afterwards the user changes it in System Settings).
    public static func request(_ done: @escaping (Bool) -> Void) {
        guard let h = handle, let sym = dlsym(h, "TCCAccessRequest") else { done(false); return }
        unsafeBitCast(sym, to: Request.self)(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }

    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}
