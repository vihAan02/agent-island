// Forwards one Claude Code or Codex hook payload to the running AgentIsland app.
//
// Runs on every hook, so it stays tiny: no Foundation and no JSON parsing. It prints
// nothing and exits 0, so it never changes a permission decision or slows a turn.
//
// The one exception is `--reply`, used only by the hooks that can be answered from the
// island: AskUserQuestion and ExitPlanMode, and the end of a turn. Those wait for the
// app and print what it sends back, which is only ever something the user chose in the
// island. If the app does not say at once that it will answer, they give up and exit 0
// like the rest.

import Darwin

/// A hook carries a tool's whole output. Past this it is dropped: half would be no use.
let largestPayload = 64 << 20
let holdByte = UInt8(ascii: "K")

func environment(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }

func quoted(_ value: String) -> String {
    var out = "\""
    for character in value.unicodeScalars {
        switch character {
        case "\"", "\\": out += "\\\(character)"
        case _ where character.value < 0x20: out += "\\u00" + (character.value < 16 ? "0" : "") + String(character.value, radix: 16)
        default: out.unicodeScalars.append(character)
        }
    }
    return out + "\""
}

/// Everything up to the end of the file, or to `limit`.
func readAll(_ fd: Int32, limit: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while bytes.count < limit, case let count = read(fd, &buffer, buffer.count), count > 0 { bytes += buffer[..<count] }
    return bytes
}

func writeAll(_ fd: Int32, _ bytes: some Collection<UInt8>) -> Bool {
    var rest = Array(bytes)[...]
    while !rest.isEmpty {
        let written = rest.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written > 0 else { return false }
        rest = rest.dropFirst(written)
    }
    return true
}

/// How long reading and writing may block. Zero is forever.
func setTimeout(_ fd: Int32, milliseconds: Int) {
    var timeout = timeval(tv_sec: milliseconds / 1000, tv_usec: Int32(milliseconds % 1000) * 1000)
    for option in [SO_SNDTIMEO, SO_RCVTIMEO] { setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size)) }
}

/// A connection to the app, or nil when it is not running. That is fine: hooks must
/// never fail because of us.
func connect() -> Int32? {
    let path = environment("AGENT_ISLAND_SOCKET") ?? (environment("HOME") ?? "/tmp") + "/Library/Application Support/AgentIsland/island.sock"
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!, path, $0.count) }
    let isConnected = withUnsafeBytes(of: &address) {
        Darwin.connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
    }
    return isConnected ? fd : nil
}

// An app that quits halfway must not take the hook down with it.
signal(SIGPIPE, SIG_IGN)

// argv[1] names the agent: "claude" (default) or "codex". `--reply` waits for an answer.
let agent = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "claude"
let wantsReply = CommandLine.arguments.contains("--reply")
let payload = readAll(STDIN_FILENO, limit: largestPayload)
guard payload.first == UInt8(ascii: "{"), payload.count < largestPayload, let app = connect() else { exit(0) }

// The payload goes through untouched, wrapped in an envelope with the bits of
// environment that say which app the session belongs to.
let variables = ["CLAUDE_EFFORT", "TERM_PROGRAM", "TERM", "__CFBundleIdentifier"]
    .compactMap { name in environment(name).map { "\(quoted(name)):\(quoted($0))" } }
let envelope = "{\"agent\":\(quoted(agent)),\"reply\":\(wantsReply),\"env\":{\(variables.joined(separator: ","))},\"payload\":"
setTimeout(app, milliseconds: 300)
guard writeAll(app, Array(envelope.utf8) + payload + [UInt8(ascii: "}")]), wantsReply else { exit(0) }

// The app reads to the end of the payload, then says whether it will answer.
shutdown(app, SHUT_WR)
setTimeout(app, milliseconds: 2000)
var first: UInt8 = 0
guard read(app, &first, 1) == 1, first == holdByte else { exit(0) }

// From here the wait is open-ended: the user answers, the app lets go, or the agent's
// own hook timeout ends it. `O` prints a permission decision to stdout; `W` prints a
// message for the model to stderr and exits 2, which wakes an `asyncRewake` hook's
// session. Anything else changes nothing.
setTimeout(app, milliseconds: 0)
let reply = readAll(app, limit: largestPayload)
switch reply.first {
case UInt8(ascii: "O"):
    _ = writeAll(STDOUT_FILENO, reply.dropFirst())
    exit(0)
case UInt8(ascii: "W"):
    _ = writeAll(STDERR_FILENO, reply.dropFirst())
    exit(2)
default:
    exit(0)
}
