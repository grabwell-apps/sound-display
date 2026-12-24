import Foundation
import ControlProtocol

// gsd: the command line and MCP server for Grabwell Sound & Display (J-04…J-10).
// It talks to the running app over a socket only this user can open; nothing goes over the network.

let bundleID = "app.grabwell.sound-display"
let socketPath = LocalControlPath.socket(bundleID: bundleID)
let appName = "Grabwell Sound & Display"

func eprint(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func out(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }

func encode(_ j: some Encodable, pretty: Bool = false) -> String {
    let e = JSONEncoder()
    e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    return (try? e.encode(j)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
}

/// Why the socket isn't there: the app isn't running (3) or local control is off (4).
func notConnected() -> CommandResult {
    if !appIsRunning() {
        return .fail(.appNotRunning, "\(appName) isn't running. Open it, then try again.")
    }
    return .fail(.localControlDisabled, "Local control is off. Turn on “Allow Local Control” in \(appName) › Settings › Controllers.")
}

/// Whether the app runs for this user (pgrep on the executable name; no AppKit needed).
func appIsRunning() -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-x", "-U", String(getuid()), "GrabwellSoundDisplay"]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

func call(_ req: CommandRequest) -> CommandResult {
    do { return try LocalControlClient.request(req, path: socketPath) }
    catch { return notConnected() }
}

let controlUsage = """
    status                                  what's playing where, levels, presets, displays
    doctor                                  checks permissions and the connection
    watch                                   one line of JSON for every change
    volume <0-100|+n|-n>                    the speaker group's volume
    mute [on|off|toggle]                    mute everything
    brightness [display <name>] <0-100|+n|-n>
    brightness method [together|individually]   what the brightness keys and controllers move
    display <issues|retry <display>|keep <display>>   displays that weren't put back as they were
    preset <name|id|next|previous>          apply a preset, or step through them in order
    preset overwrite <name|id>              replace a preset's contents with the current settings
    output <toggle|only|mute|volume> <device> [value]
    output role <device> <unassigned|fl|fr|c|ls|rs|sub>   speaker role in the layout
    output swap <device> [on|off|toggle]    swap left and right on one speaker
    output channels <device> <left> <right>|reset   physical channels (1-based)
    output test <device>                    a quiet tone on its left, then right channel
    output prepare <device> [on|off|toggle] keep it ready for effects (no gap; a little latency)
    layout [stereo|4.0|5.1|swap|clear|test] speaker layout for stereo pairs and surround
    alert [output <device|follow|system>] [volume <0-100|+n|-n>]   alert sounds
    offline [forget <device>]               outputs that aren't connected
    retry                                   try audio processing again after it stopped
    correction search <text>                headphone corrections by brand, model or creator
    correction apply <output> <preset id>   make a catalogue preset the output's correction
    correction remove <output>              remove the output's headphone correction
    effects list <output|app>               the effect chain, numbered
    effects bypass-plugins <output|app> [on|off|toggle]   skip every Audio Unit (still editable)
    effects restore <output|app> <number>   put an effect back to how it was when added
    input <select|volume|mute> <device> [value]
    input <next|previous>                   step the microphone through the inputs
    app <volume|mute|boost|reset> <app> [value]
    media <play-pause|play|pause|next|previous|seek> [seconds]
    virtual <list|add WxH [hidpi]|remove <name>>   virtual displays
    shortcut <list|add <action> <keys>|remove <action>>   e.g. shortcut add volumeDown ctrl+option+down
    midi <status|on|off|bind <device> <cc:ch:n|note:ch:n> <target> [relative]|unbind <device> <control>>
    mcp                                     run as an MCP server on stdin/stdout
    skill                                   print instructions for AI agents
"""

// MARK: Skill text (J-08, J-13)

let skill = """
---
name: grabwell-sound-display
description: Control Mac sound and displays through Grabwell Sound & Display - volume, mute, speakers, microphones, per-app volume, display brightness, presets and music playback.
---

# Grabwell Sound & Display

Use the `gsd` command (or the `gsd mcp` server). The app must be running with Settings › Controllers ›
“Allow Local Control” on. Start with a read-only check:

    gsd doctor --json
    gsd status --json

Commands (levels are whole percentages 0-100; volume and brightness also take +n / -n steps):

\(controlUsage)

- Add `--json` for JSON (automatic when piped) and `--dry-run` to see what would happen without doing it.
- Name targets by the id shown in `status`, or by a unique name. When a name matches several, the error lists ids.
- Exit codes: 0 ok, 2 invalid arguments, 3 app not running, 4 local control off, 6 version mismatch, 7 unavailable,
  9 not found, 10 ambiguous target. Errors go to stderr with a hint.
- Brightness from here never goes above 100%.
"""

// MARK: MCP server (J-09)

struct Tool { let name: String; let description: String; let schema: JSON; let args: ([String: JSON]) -> [String]? }

func str(_ a: [String: JSON], _ k: String) -> String? {
    if let s = a[k]?.string { return s }
    if let n = a[k]?.number { return n == n.rounded() ? String(Int(n)) : String(n) }
    if let b = a[k]?.bool { return b ? "on" : "off" }
    return nil
}
func step(_ a: [String: JSON], _ k: String) -> String? {
    guard let n = a[k]?.number else { return a[k]?.string }
    return n >= 0 ? "+\(Int(n))" : "\(Int(n))"
}
func schema(_ props: [String: (String, String)], required: [String] = []) -> JSON {
    var p: [String: JSON] = [:]
    for (k, v) in props { p[k] = .object(["type": .string(v.0), "description": .string(v.1)]) }
    p["dry_run"] = .object(["type": .string("boolean"), "description": .string("Only report what would happen")])
    return .object(["type": .string("object"), "properties": .object(p), "required": .array(required.map(JSON.string))])
}

let tools: [Tool] = [
    Tool(name: "get_status", description: "Volume, mute, outputs, inputs, apps making sound, displays, presets and Now Playing.",
         schema: schema([:])) { _ in ["status"] },
    Tool(name: "doctor", description: "Checks the connection, permissions (without prompting) and hardware readiness.",
         schema: schema([:])) { _ in ["doctor"] },
    Tool(name: "set_volume", description: "Sets the speaker group's volume.",
         schema: schema(["level": ("number", "0-100")], required: ["level"])) { a in str(a, "level").map { ["volume", $0] } },
    Tool(name: "adjust_volume", description: "Steps the speaker group's volume up or down.",
         schema: schema(["step": ("number", "-100…100, e.g. 10 or -10")], required: ["step"])) { a in step(a, "step").map { ["volume", $0] } },
    Tool(name: "set_mute", description: "Mutes or unmutes everything.",
         schema: schema(["state": ("string", "on, off or toggle")])) { a in ["mute", str(a, "state") ?? "toggle"] },
    Tool(name: "set_brightness", description: "Sets the brightness of the selected displays, or of one display (max 100).",
         schema: schema(["level": ("number", "0-100"), "display": ("string", "display id or name (optional)")], required: ["level"])) { a in
        guard let l = str(a, "level") else { return nil }
        if let d = str(a, "display") { return ["brightness", "display", d, l] }
        return ["brightness", l]
    },
    Tool(name: "adjust_brightness", description: "Steps brightness up or down (stops at 100).",
         schema: schema(["step": ("number", "-100…100"), "display": ("string", "display id or name (optional)")], required: ["step"])) { a in
        guard let s = step(a, "step") else { return nil }
        if let d = str(a, "display") { return ["brightness", "display", d, s] }
        return ["brightness", s]
    },
    Tool(name: "display_recovery", description: "Lists displays that weren't put back as they were (after being turned off, reconnected or a mode change), retries restoring one, or keeps its current mode.",
         schema: schema(["action": ("string", "issues, retry or keep"), "display": ("string", "for retry/keep: display id or name")], required: ["action"])) { a in
        guard let ac = str(a, "action") else { return nil }
        return ["display", ac] + (str(a, "display").map { [$0] } ?? [])
    },
    Tool(name: "apply_preset", description: "Applies a saved preset, or the next or previous one in the list.",
         schema: schema(["preset": ("string", "preset id or name, or next / previous")], required: ["preset"])) { a in str(a, "preset").map { ["preset", $0] } },
    Tool(name: "control_output", description: "Adds/removes a speaker (toggle), plays only on it (only), mutes it, sets its volume, gives it a layout role (role), swaps its left and right (swap) or plays a left/right test tone (test).",
         schema: schema(["action": ("string", "toggle, only, mute, volume, role, swap or test"), "device": ("string", "output id or name"),
                         "value": ("string", "for mute/swap: on/off/toggle; for volume: 0-100 or +n/-n; for role: unassigned, fl, fr, c, ls, rs or sub")], required: ["action", "device"])) { a in
        guard let ac = str(a, "action"), let d = str(a, "device") else { return nil }
        return ["output", ac, d] + (str(a, "value").map { [$0] } ?? [])
    },
    Tool(name: "headphone_correction", description: "Searches the bundled headphone correction catalogue (OPRA, CC BY-SA 4.0; presets credited to their creators) by brand, model or creator, applies a preset to an output, or removes an output's correction.",
         schema: schema(["action": ("string", "search, apply or remove"), "text": ("string", "for search: brand, model or creator"),
                         "device": ("string", "for apply/remove: output id or name"), "preset": ("string", "for apply: preset id from search")], required: ["action"])) { a in
        guard let ac = str(a, "action") else { return nil }
        switch ac {
        case "search": return str(a, "text").map { ["correction", "search", $0] }
        case "apply": guard let d = str(a, "device"), let p = str(a, "preset") else { return nil }; return ["correction", "apply", d, p]
        case "remove": return str(a, "device").map { ["correction", "remove", $0] }
        default: return nil
        }
    },
    Tool(name: "control_input", description: "Chooses the microphone (or steps to the next or previous one), sets its level or mutes it.",
         schema: schema(["action": ("string", "select, volume, mute, next or previous"), "device": ("string", "microphone id or name (default: current)"),
                         "value": ("string", "for mute: on/off/toggle; for volume: 0-100 or +n/-n")], required: ["action"])) { a in
        guard let ac = str(a, "action") else { return nil }
        return ["input", ac] + (str(a, "device").map { [$0] } ?? []) + (str(a, "value").map { [$0] } ?? [])
    },
    Tool(name: "control_app_audio", description: "Sets one app's volume, mute or boost, or resets it.",
         schema: schema(["action": ("string", "volume, mute, boost or reset"), "app": ("string", "bundle id or app name"),
                         "value": ("string", "0-100, +n/-n, or on/off/toggle")], required: ["action", "app"])) { a in
        guard let ac = str(a, "action"), let app = str(a, "app") else { return nil }
        return ["app", ac, app] + (str(a, "value").map { [$0] } ?? [])
    },
    Tool(name: "control_media", description: "Play, pause, next, previous or seek in Music or Spotify (falls back to the media keys).",
         schema: schema(["action": ("string", "play-pause, play, pause, next, previous or seek"), "seconds": ("number", "for seek")], required: ["action"])) { a in
        guard let ac = str(a, "action") else { return nil }
        return ["media", ac] + (str(a, "seconds").map { [$0] } ?? [])
    },
]

func mcpReply(_ id: JSON, result: JSON) { out(encode(JSON.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))) }
func mcpError(_ id: JSON, _ code: Int, _ message: String) {
    out(encode(JSON.object(["jsonrpc": .string("2.0"), "id": id, "error": .object(["code": .number(Double(code)), "message": .string(message)])])))
}

struct MCPServer {
    let name: String
    let instructions: String
    let tools: [Tool]
    let statusResource: Bool
}

let soundServer = MCPServer(name: "grabwell-sound-display",
                            instructions: "Controls Mac sound and displays through \(appName). Call get_status first. Levels are 0-100.",
                            tools: tools, statusResource: true)

func runMCP(_ server: MCPServer) -> Never {
    while let line = Swift.readLine(strippingNewline: true) {
        guard !line.isEmpty, let data = line.data(using: .utf8), let msg = try? JSONDecoder().decode(JSON.self, from: data) else { continue }
        let method = msg["method"]?.string ?? ""
        guard let id = msg["id"] else { continue } // notifications need no answer
        let params = msg["params"]
        switch method {
        case "initialize":
            let asked = params?["protocolVersion"]?.string ?? "2025-06-18"
            mcpReply(id, result: .object([
                "protocolVersion": .string(asked),
                "capabilities": .object(["tools": .object([:]), "resources": .object([:])]),
                "serverInfo": .object(["name": .string(server.name), "version": .string("1")]),
                "instructions": .string(server.instructions),
            ]))
        case "ping":
            mcpReply(id, result: .object([:]))
        case "tools/list":
            mcpReply(id, result: .object(["tools": .array(server.tools.map { .object(["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.schema]) })]))
        case "tools/call":
            let name = params?["name"]?.string ?? ""
            var args: [String: JSON] = [:]
            if case .object(let o)? = params?["arguments"] { args = o }
            guard let tool = server.tools.first(where: { $0.name == name }) else { mcpError(id, -32602, "Unknown tool \(name)"); continue }
            guard let a = tool.args(args) else {
                mcpReply(id, result: .object(["isError": .bool(true), "content": .array([.object(["type": .string("text"), "text": .string("Missing or invalid arguments for \(name).")])])]))
                continue
            }
            let r = call(CommandRequest(a, dryRun: args["dry_run"]?.bool ?? false))
            mcpReply(id, result: .object([
                "isError": .bool(r.code != .ok),
                "content": .array([.object(["type": .string("text"), "text": .string(r.text + "\n\n" + encode(r.json))])]),
                "structuredContent": .object(["code": .number(Double(r.code.rawValue)), "result": r.json]),
            ]))
        case "resources/list" where !server.statusResource:
            mcpReply(id, result: .object(["resources": .array([])]))
        case "resources/list":
            mcpReply(id, result: .object(["resources": .array([.object(["uri": .string("gsd://status"), "name": .string("status"),
                                                                       "mimeType": .string("application/json"), "description": .string("Current sound and display status")])])]))
        case "resources/read":
            let r = call(CommandRequest(["status"]))
            mcpReply(id, result: .object(["contents": .array([.object(["uri": .string("gsd://status"), "mimeType": .string("application/json"), "text": .string(encode(r.json))])])]))
        default:
            mcpError(id, -32601, "Method not found: \(method)")
        }
    }
    exit(0)
}

// MARK: Main

var argv = Array(CommandLine.arguments.dropFirst())
var forceJSON = false, dryRun = false
argv.removeAll { a in
    switch a {
    case "--json": forceJSON = true; return true
    case "--dry-run": dryRun = true; return true
    default: return false
    }
}
let json = forceJSON || isatty(STDOUT_FILENO) == 0

switch argv.first {
case nil, "help", "--help", "-h":
    out("Usage: gsd <command> [--json] [--dry-run]\n\n" + controlUsage)
    exit(argv.isEmpty ? 2 : 0)
case "skill":
    out(skill)
    exit(0)
case "mcp":
    runMCP(soundServer)
case "watch":
    do {
        let fd = try LocalControlClient.connect(socketPath)
        guard LocalControlClient.send(CommandRequest(["watch"]), fd: fd) else { throw LocalControlClient.Failure.refused }
        var buffer = Data()
        while let line = LocalControlClient.readLine(fd: fd, buffer: &buffer) {
            out(String(data: line, encoding: .utf8) ?? "")
        }
        exit(0)
    } catch {
        let r = notConnected()
        eprint(r.text)
        exit(r.code.rawValue)
    }
default:
    let r = call(CommandRequest(argv, dryRun: dryRun))
    if json { out(encode(r.json, pretty: isatty(STDOUT_FILENO) != 0)) }
    else if r.code == .ok || argv.first == "doctor" { out(r.text) }
    if r.code != .ok && !(argv.first == "doctor" && !json) { eprint(r.text) }
    exit(r.code.rawValue)
}
