// The one part of Agent Island that runs as root, for the two things macOS lets only
// root do: keep a Mac with a closed lid awake, and schedule a wake.
//
// launchd starts it when the app connects, and it takes six requests: hold, release,
// ping, wake, cancel, and status. It never runs anything a client names. Sleep is only
// off while a client is connected and answering, so an app that quits, crashes, or hangs
// cannot leave the Mac awake.
//
// Installed and removed by scripts/power-helper.sh.

import Foundation
import launch

let arguments = Array(CommandLine.arguments.dropFirst())

func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

guard arguments.first == "serve" else {
    #if DEBUG
    if let path = value(after: "--socket") { exit(PowerClient.run(arguments, path: path)) }
    #endif
    exit(PowerClient.run(arguments))
}

/// The sockets launchd is holding for the helper, named in its property list.
func launchdSockets() -> [Int32] {
    // launchd points this at an array of its own, which is then ours to free.
    let placeholder = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    defer { placeholder.deallocate() }
    var sockets = placeholder, count = 0
    guard launch_activate_socket("Listener", &sockets, &count) == 0, sockets != placeholder else { return [] }
    defer { free(sockets) }
    return Array(UnsafeBufferPointer(start: sockets, count: count))
}

func serve() -> PowerServer {
    #if DEBUG
    if let folder = value(after: "--dry-run") {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!, folder + "/sock", $0.count) }
        unlink(folder + "/sock")
        let isBound = withUnsafeBytes(of: &address) {
            bind(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) == 0
        }
        guard isBound, listen(fd, 8) == 0 else { fatalError("cannot listen in \(folder)") }
        let server = PowerServer(power: DryPower(folder: folder), user: getuid())
        server.start(listeningOn: [fd])
        return server
    }
    #endif
    guard getuid() == 0, let user = value(after: "--user").flatMap(uid_t.init) else {
        print("The power helper is started by launchd. Install it with scripts/power-helper.sh install")
        exit(2)
    }
    let server = PowerServer(power: MacPower(), user: user)
    server.start(listeningOn: launchdSockets())
    return server
}

let server = serve()
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    server.stop()
    exit(0)
}
termination.activate()
dispatchMain()
