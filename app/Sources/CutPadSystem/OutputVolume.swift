// Default OUTPUT device volume + mute (spec §7), listener driven, follows default-device
// changes. Read-only: CutPad never changes the output volume (the pad's knob sends media
// keys; this only mirrors the result back to the pad).
import Combine
import CoreAudio
import Foundation

@MainActor
public final class OutputVolumeMonitor: ObservableObject {
    /// 0…1, or nil when the default output device has no volume control.
    @Published public private(set) var volume: Float?
    @Published public private(set) var muted = false
    @Published public private(set) var deviceName: String?

    /// Coalesces bursts of CoreAudio notifications (≤ 1 read per interval; listeners only, no polling).
    public let coalesce: TimeInterval
    private var started = false
    private var device: AudioDeviceID?
    private typealias Listener = (obj: AudioObjectID, addr: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)
    private var systemListeners: [Listener] = []
    private var deviceListeners: [Listener] = []
    private var pending = false
    private var lastRead = Date.distantPast

    public init(coalesce: TimeInterval = 0.05) { self.coalesce = coalesce }

    /// Tests / previews: set values without touching CoreAudio (only while not started).
    public func inject(volume: Float?, muted: Bool, deviceName: String? = "Test Output") {
        guard !started else { return }
        set(volume: volume, muted: muted, name: deviceName)
    }

    public func start() {
        guard !started else { return }
        started = true
        var a = AudioInput.addr(kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.attachDefault() } }
        }
        if AudioObjectAddPropertyListenerBlock(AudioInput.system, &a, DispatchQueue.main, block) == noErr {
            systemListeners.append((AudioInput.system, a, block))
        }
        attachDefault()
    }

    public func stop() {
        guard started else { return }
        started = false
        remove(&systemListeners)
        remove(&deviceListeners)
        device = nil
    }

    // MARK: CoreAudio

    static func addrs(_ sel: AudioObjectPropertySelector) -> [AudioObjectPropertyAddress] {
        AudioInput.elementsToTry.map { AudioInput.addr(sel, kAudioObjectPropertyScopeOutput, $0) }
    }

    static func defaultOutputDevice() -> AudioDeviceID? {
        var a = AudioInput.addr(kAudioHardwarePropertyDefaultOutputDevice)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(AudioInput.system, &a, 0, nil, &size, &dev)
        return (st == noErr && dev != kAudioObjectUnknown) ? dev : nil
    }

    /// Main element volume if present, else channels 1/2 averaged.
    static func readVolume(_ dev: AudioDeviceID) -> Float? {
        let all = addrs(kAudioDevicePropertyVolumeScalar)
        if let v = AudioInput.getFloat(dev, all[0]) { return v }
        let ch = all.dropFirst().compactMap { AudioInput.getFloat(dev, $0) }
        return ch.isEmpty ? nil : ch.reduce(0, +) / Float(ch.count)
    }

    static func readMuted(_ dev: AudioDeviceID) -> Bool {
        let all = addrs(kAudioDevicePropertyMute)
        if let v = AudioInput.getUInt32(dev, all[0]) { return v != 0 }
        let ch = all.dropFirst().compactMap { AudioInput.getUInt32(dev, $0) }
        return !ch.isEmpty && ch.allSatisfy { $0 != 0 }
    }

    private func attachDefault() {
        guard started else { return }
        let dev = Self.defaultOutputDevice()
        if dev != device {
            remove(&deviceListeners)
            device = dev
            if let dev {
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleRead() } }
                }
                for var a in Self.addrs(kAudioDevicePropertyVolumeScalar) + Self.addrs(kAudioDevicePropertyMute)
                where AudioObjectHasProperty(dev, &a) {
                    if AudioObjectAddPropertyListenerBlock(dev, &a, DispatchQueue.main, block) == noErr {
                        deviceListeners.append((dev, a, block))
                    }
                }
            }
        }
        read()
    }

    private func scheduleRead() {
        guard started, !pending else { return }
        let wait = max(0, coalesce - Date().timeIntervalSince(lastRead))
        if wait == 0 { read(); return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.pending = false; self?.read() }
        }
    }

    private func read() {
        lastRead = Date()
        guard let dev = device else { set(volume: nil, muted: false, name: nil); return }
        set(volume: Self.readVolume(dev), muted: Self.readMuted(dev), name: AudioInput.name(dev))
    }

    private func set(volume v: Float?, muted m: Bool, name: String?) {
        let v = v.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }   // a driver can report NaN
        if v != volume { volume = v }
        if m != muted { muted = m }
        if name != deviceName { deviceName = name }
    }

    private func remove(_ list: inout [Listener]) {
        for l in list {
            var a = l.addr
            AudioObjectRemovePropertyListenerBlock(l.obj, &a, DispatchQueue.main, l.block)
        }
        list = []
    }
}
