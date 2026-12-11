// CoreAudio helpers for the system default input device: running state, mute, volume.
import CoreAudio
import Foundation

enum AudioInput {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let elementsToTry: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func defaultInputDevice() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDefaultInputDevice)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(system, &a, 0, nil, &size, &dev)
        return (st == noErr && dev != kAudioObjectUnknown) ? dev : nil
    }

    static func has(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        return AudioObjectHasProperty(dev, &a)
    }

    static func settable(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var s: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &a, &s) == noErr && s.boolValue
    }

    static func getUInt32(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress) -> UInt32? {
        var a = a
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func getFloat(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Float32? {
        var a = a
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    @discardableResult
    static func setUInt32(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: UInt32) -> Bool {
        var a = a, v = v
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    @discardableResult
    static func setFloat(_ dev: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: Float32) -> Bool {
        var a = a, v = v
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    static func uid(_ dev: AudioDeviceID) -> String? {
        var a = addr(kAudioDevicePropertyDeviceUID)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    static func name(_ dev: AudioDeviceID) -> String? {
        var a = addr(kAudioObjectPropertyName)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    static func isRunningSomewhere(_ dev: AudioDeviceID) -> Bool {
        (getUInt32(dev, addr(kAudioDevicePropertyDeviceIsRunningSomewhere)) ?? 0) != 0
    }

    // MARK: mute / volume (input scope)

    static func muteAddrs() -> [AudioObjectPropertyAddress] {
        elementsToTry.map { addr(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, $0) }
    }

    static func volumeAddrs() -> [AudioObjectPropertyAddress] {
        elementsToTry.map { addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, $0) }
    }

    /// Hardware mute flag, from the main element or the first channel that has one.
    static func readMute(_ dev: AudioDeviceID) -> Bool? {
        for a in muteAddrs() { if let v = getUInt32(dev, a) { return v != 0 } }
        return nil
    }

    /// Input volume scalar, from the main element or the first channel that has one.
    static func readVolume(_ dev: AudioDeviceID) -> Float32? {
        for a in volumeAddrs() { if let v = getFloat(dev, a) { return v } }
        return nil
    }

    /// Muted if the mute flag is set or the input volume is 0.
    static func isMuted(_ dev: AudioDeviceID) -> Bool {
        if readMute(dev) == true { return true }
        if let v = readVolume(dev), v <= 0.0001 { return true }
        return false
    }

    /// Set kAudioDevicePropertyMute: main element if settable, else each settable channel.
    static func setMuteFlag(_ dev: AudioDeviceID, _ muted: Bool) -> Bool {
        let all = muteAddrs()
        if settable(dev, all[0]) { return setUInt32(dev, all[0], muted ? 1 : 0) }
        var ok = false
        for a in all.dropFirst() where settable(dev, a) { ok = setUInt32(dev, a, muted ? 1 : 0) || ok }
        return ok
    }

    static func canSetMuteFlag(_ dev: AudioDeviceID) -> Bool { muteAddrs().contains { settable(dev, $0) } }
    static func canSetVolume(_ dev: AudioDeviceID) -> Bool { volumeAddrs().contains { settable(dev, $0) } }

    /// Set input volume: main element if settable, else each settable channel.
    static func setVolume(_ dev: AudioDeviceID, _ v: Float32) -> Bool {
        let all = volumeAddrs()
        if settable(dev, all[0]) { return setFloat(dev, all[0], v) }
        var ok = false
        for a in all.dropFirst() where settable(dev, a) { ok = setFloat(dev, a, v) || ok }
        return ok
    }
}

// MARK: which apps are capturing audio input (macOS 14.2+ process objects)

extension AudioInput {
    /// Bundle-ID prefixes of apps whose mic use can mean a meeting: browsers (their
    /// helper processes do the capture) and native meeting apps. Other mic users on this
    /// Mac, e.g. a voice-note app keeping the mic open all day, are ignored.
    static let meetingCapturePrefixes = [
        "company.thebrowser.", "com.google.Chrome", "com.apple.WebKit", "com.apple.Safari",
        "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.",
        "us.zoom.", "com.microsoft.teams", "com.apple.FaceTime",
    ]

    /// Bundle IDs of processes currently capturing audio input.
    static func inputCapturingBundleIDs() -> [String] {
        var a = addr(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        var out: [String] = []
        for id in ids {
            guard getUInt32(id, addr(kAudioProcessPropertyIsRunningInput)) == 1 else { continue }
            var pa = addr(kAudioProcessPropertyBundleID)
            var bid: Unmanaged<CFString>?
            var bsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(id, &pa, 0, nil, &bsize, &bid) == noErr, let b = bid {
                out.append(b.takeRetainedValue() as String)
            }
        }
        return out
    }

    /// True if a browser or meeting app is capturing the microphone.
    static func meetingAppCapturingInput() -> Bool {
        inputCapturingBundleIDs().contains { id in meetingCapturePrefixes.contains { id.hasPrefix($0) } }
    }
}

/// `AudioInput.meetingAppCapturingInput()` with the per-process bundle IDs cached: a process
/// object's bundle ID never changes, so each poll reads the process list once and then
/// `IsRunningInput` only for browser/meeting-app processes (instead of two CoreAudio IPC
/// round trips for every audio process on the system).
final class CaptureScanner {
    /// Process object id -> is a meeting-capable app (browser / meeting app).
    private var isMeetingApp: [AudioObjectID: Bool] = [:]

    func meetingAppCapturing() -> Bool {
        var a = AudioInput.addr(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioInput.system, &a, 0, nil, &size) == noErr, size > 0 else {
            isMeetingApp.removeAll()
            return false
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioInput.system, &a, 0, nil, &size, &ids) == noErr else { return false }
        ids = Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
        if isMeetingApp.count > ids.count * 2 + 16 {
            let live = Set(ids)
            isMeetingApp = isMeetingApp.filter { live.contains($0.key) }
        }
        var found = false
        for id in ids {
            let meetingApp: Bool
            if let known = isMeetingApp[id] {
                meetingApp = known
            } else {
                let bid = Self.bundleID(id) ?? ""     // no bundle ID: never a meeting app
                meetingApp = AudioInput.meetingCapturePrefixes.contains { bid.hasPrefix($0) }
                isMeetingApp[id] = meetingApp
            }
            if meetingApp, !found, AudioInput.getUInt32(id, AudioInput.addr(kAudioProcessPropertyIsRunningInput)) == 1 {
                found = true
            }
        }
        return found
    }

    private static func bundleID(_ id: AudioObjectID) -> String? {
        var pa = AudioInput.addr(kAudioProcessPropertyBundleID)
        var bid: Unmanaged<CFString>?
        var bsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &pa, 0, nil, &bsize, &bid) == noErr, let b = bid else { return nil }
        return b.takeRetainedValue() as String
    }
}
