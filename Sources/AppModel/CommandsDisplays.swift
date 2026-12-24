import Foundation
import DisplayCore

// Display commands added in M14: the brightness adjustment method (F-14) and display recovery (F-15).
extension CommandCenter {
    /// `brightness method [together|individually]`.
    func brightnessMethod(_ a: [String], dry: Bool) -> CommandResult {
        let d = state.display
        guard let word = a.first?.lowercased() else {
            return CommandResult(.ok, "Brightness keys and controllers adjust \(d.prefs.adjustment == .together ? "every selected display together" : "one selected display at a time (the one under the pointer)")",
                                 .object(["method": .string(d.prefs.adjustment.rawValue)]))
        }
        let m: BrightnessAdjustment
        switch word {
        case "together", "group", "all": m = .together
        case "individually", "individual", "each", "one": m = .individually
        default: return .fail(.invalidArguments, "brightness method [together|individually]")
        }
        if dry { return plan("adjust brightness \(m.rawValue).", ["method": .string(m.rawValue)]) }
        d.prefs.adjustment = m
        return CommandResult(.ok, m.title, .object(["method": .string(m.rawValue)]))
    }

    /// `display issues`, `display retry <name>`, `display keep <name>`.
    func displayCommand(_ a: [String], dry: Bool) -> CommandResult {
        let d = state.display
        let usage = "display <issues|retry <display>|keep <display>>"
        guard let verb = a.first?.lowercased() else { return .fail(.invalidArguments, usage) }
        switch verb {
        case "issues", "recovery":
            let issues = d.sortedIssues
            var lines = [d.recoverySummary ?? "Every display is as it was saved."]
            for i in issues { lines.append("  \(i.name)   [\(i.uuid)]"); for p in i.problems { lines.append("    • \(p.text)") } }
            if let r = d.recordsProblem { lines.append(r) }
            return CommandResult(.ok, lines.joined(separator: "\n"), .object(["issues": .array(issues.map(issueJSON))]))
        case "retry", "keep":
            guard a.count > 1 else { return .fail(.invalidArguments, usage) }
            let all = d.sortedIssues
            switch find(a[1], in: all, id: \.uuid, name: \.name) {
            case .none: return .fail(.notFound, "No display named “\(a[1])” needs attention. Run `display issues`.")
            case .many(let ids): return ambiguous("display", a[1], ids)
            case .one(let i):
                if verb == "retry" {
                    guard d.display(i.uuid) != nil else { return .fail(.unavailable, "\(i.name) isn't connected.") }
                    if dry { return plan("restore \(i.name) from its saved settings again.", ["id": .string(i.uuid)]) }
                    d.retryRestore(i.uuid)
                    let left = d.recoveryIssues[i.uuid]
                    let text = d.restoring.contains(i.uuid) ? "Restoring \(i.name)…" : left == nil ? "\(i.name) restored" : "\(i.name) still needs attention"
                    return CommandResult(left == nil ? .ok : .unavailable, text, .object(["id": .string(i.uuid), "restored": .bool(left == nil)]))
                }
                if dry { return plan("keep \(i.name) as it is and stop restoring it.", ["id": .string(i.uuid)]) }
                d.keepCurrent(i.uuid)
                return CommandResult(.ok, "\(i.name) keeps its current mode", .object(["id": .string(i.uuid)]))
            }
        default: return .fail(.invalidArguments, usage)
        }
    }

    func issueJSON(_ i: RecoveryIssue) -> JSON {
        .object(["id": .string(i.uuid), "name": .string(i.name), "problems": .array(i.problems.map { .string($0.text) })])
    }
}
