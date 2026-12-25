import Foundation
import Observation

/// Whether the lid helper is installed, and the way to change that.
///
/// The work is done by `power-helper.sh`, the same script as from a terminal. It has macOS
/// ask for the password, so the app never sees it.
@MainActor
@Observable
final class PowerHelper {
    enum State: Equatable {
        case notInstalled, installed
        /// Left by another version of the app.
        case outdated
    }

    /// Goes up with every change to how the app and the helper talk. The helper has its
    /// own copy of this number, in `PowerServer`.
    private static let version = "1"
    private static let binary = "/Library/PrivilegedHelperTools/com.agentisland.power"

    private(set) var state = State.notInstalled
    private(set) var isBusy = false
    private(set) var error: String?
    /// Called once it has been installed or removed, since what is held can depend on it.
    @ObservationIgnored var onChange: @MainActor () -> Void = {}

    init() { refresh() }

    static var isInstalled: Bool { PowerHelperLink.testSocket != nil || FileManager.default.isExecutableFile(atPath: binary) }

    /// Only a bundled app has the script and the helper to install.
    let canInstall = Bundle.main.path(forResource: "power-helper", ofType: "sh") != nil

    func refresh() {
        guard Self.isInstalled else { return state = .notInstalled }
        Task {
            let (_, output) = await Self.run(Self.binary, ["version"])
            state = output == Self.version ? .installed : .outdated
        }
    }

    func install() { change("install") }
    func uninstall() { change("uninstall") }

    private func change(_ command: String) {
        guard !isBusy, let script = Bundle.main.path(forResource: "power-helper", ofType: "sh"),
              let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("agent-island-power").path else { return }
        isBusy = true
        error = nil
        Task {
            let (succeeded, output) = await Self.run("/bin/bash", [script, command], environment: ["POWER_HELPER": helper])
            // Backing out of the password dialog is not a failure.
            if !succeeded, !output.contains("(-128)") { error = output.isEmpty ? "The change did not go through." : output }
            isBusy = false
            refresh()
            onChange()
        }
    }

    private nonisolated static func run(_ path: String, _ arguments: [String], environment: [String: String] = [:]) async -> (succeeded: Bool, output: String) {
        await Task.detached {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = pipe
            guard (try? process.run()) != nil else { return (false, "") }
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (process.terminationStatus == 0, output.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }
}
