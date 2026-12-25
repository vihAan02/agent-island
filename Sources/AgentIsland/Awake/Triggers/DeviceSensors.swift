import CoreAudio
import CoreBluetooth
import Foundation
import IOBluetooth
import IOKit

/// Something that can be plugged in, paired, played through, or mounted.
struct Device: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// What stays the same from one time to the next.
    var id: String
    var name: String
}

@MainActor
enum Devices {
    /// What is plugged in over USB. Known by maker and model, so that any one of them will do.
    static func usb() -> [Device] {
        var devices: Set<Device> = [], iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() }
            guard let maker = value("idVendor") as? Int, let model = value("idProduct") as? Int else { continue }
            let name = (value("USB Product Name") as? String ?? value("kUSBProductString") as? String ?? "").trimmingCharacters(in: .whitespaces)
            devices.insert(Device(id: String(format: "%04x:%04x", maker, model), name: name.isEmpty ? "USB device" : name))
        }
        return sorted(devices)
    }

    static var mayUseBluetooth: Bool { CBManager.authorization == .allowedAlways }

    /// Paired devices, and the ids of those connected now. Nil unless the user has allowed
    /// it: just asking would otherwise bring up the question.
    static func bluetooth() -> (paired: [Device], connected: Set<String>)? {
        guard mayUseBluetooth else { return nil }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { device -> (Device, Bool)? in
            guard let id = device.addressString else { return nil }
            return (Device(id: id, name: device.name ?? id), device.isConnected())
        }
        return (sorted(Set(paired.map(\.0))), Set(paired.filter(\.1).map(\.0.id)))
    }

    /// Where sound comes out now.
    static func audioOutput() -> Device? {
        var output = AudioObjectID(0)
        guard get(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject), &output), output != 0 else { return nil }
        return device(output)
    }

    static func audioOutputs() -> [Device] {
        var address = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return sorted(Set(ids.filter { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr && size > 0
        }.compactMap(device)))
    }

    /// Mounted drives, disk images, and network drives, without the one the Mac runs from.
    static func drives() -> [Device] { sorted(Set(mounted().map(\.device))) }

    /// Where a drive is mounted now.
    nonisolated static func folder(ofDrive id: String) -> URL? { mounted().first { $0.device.id == id }?.folder }

    private nonisolated static func mounted() -> [(device: Device, folder: URL)] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []).filter { $0.path != "/" }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            // A network drive has no id of its own.
            return (Device(id: values?.volumeUUIDString ?? url.path, name: values?.volumeName ?? url.lastPathComponent), url)
        }
    }

    private static func sorted(_ devices: Set<Device>) -> [Device] {
        devices.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    private static func device(_ id: AudioObjectID) -> Device? {
        var uid = "" as CFString, name = "" as CFString
        guard get(kAudioDevicePropertyDeviceUID, of: id, &uid), get(kAudioObjectPropertyName, of: id, &name) else { return nil }
        return Device(id: uid as String, name: name as String)
    }

    private static func address(_ property: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<Value>(_ property: AudioObjectPropertySelector, of object: AudioObjectID, _ value: inout Value) -> Bool {
        var address = address(property), size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr }
    }
}

/// Puts up macOS's own question, by touching Bluetooth for the first time.
@MainActor
enum BluetoothPermission {
    static func ask() async -> Bool {
        // Without the text that says why, macOS ends the app instead of asking.
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else { return false }
        let manager = CBCentralManager(delegate: nil, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        // The answer comes with no delegate call that is sure to arrive, so look for it.
        for _ in 0..<600 where CBManager.authorization == .notDetermined { try? await Task.sleep(for: .milliseconds(200)) }
        return withExtendedLifetime(manager) { Devices.mayUseBluetooth }
    }
}
