import CoreAudio

/// A microphone macOS lists. No name: the choice goes by what a device is, not what it is called.
public struct InputDevice: Equatable {
    public var id: UInt32
    /// Stays the same across restarts and reconnections, which the id doesn't.
    public var uid: String
    public var transport: UInt32

    public init(id: UInt32, uid: String, transport: UInt32) {
        (self.id, self.uid, self.transport) = (id, uid, transport)
    }
}

/// Which microphone to record from. macOS moves its input to wireless headphones as they connect,
/// and they then drop to call quality, so a Bluetooth microphone is passed over for another.
public enum MicrophoneChoice {
    /// Real microphones wired to the Mac, the preferred first. Virtual and grouped devices may be
    /// silent, and an iPhone's microphone may be across the house, so neither is ever picked.
    private static let wired = [
        kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
        kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
        kAudioDeviceTransportTypePCI,
    ]

    public static func avoids(_ device: InputDevice) -> Bool {
        device.transport == kAudioDeviceTransportTypeBluetooth
            || device.transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// What to record from in place of the system's input, or nil to use that: it is fine, or there
    /// is no wired microphone. `last` is the one most recently used without being passed over.
    public static func replacement(for system: InputDevice, among inputs: [InputDevice],
                                   last: String?) -> InputDevice? {
        guard avoids(system) else { return nil }
        let usable = inputs.compactMap { device in
            wired.firstIndex(of: device.transport).map { (rank: $0, device: device) }
        }
        return usable.first { $0.device.uid == last }?.device ?? usable.min { $0.rank < $1.rank }?.device
    }
}
