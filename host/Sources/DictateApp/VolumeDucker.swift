import AudioToolbox
import CoreAudio
import Foundation

/// CoreAudio system output volume ducker powered by Faber's `Audio.duck_*` fade arithmetic.
final class VolumeDucker {
    private struct Session {
        let device: AudioObjectID
        let uid: String?
        let original: Float32
        var lastSet: Float32
    }

    private static let defaultsKey = "duckedOutputFaber"
    private var session: Session?
    private var timer: Timer?

    init() {
        recoverAfterCrash()
    }

    func duck() {
        if session == nil {
            guard let device = Self.defaultOutput(),
                  Self.isSettable(device),
                  let volume = Self.volume(device), volume > 0.001
            else { return }
            let current = Session(device: device, uid: Self.uid(device), original: volume, lastSet: volume)
            session = current
            UserDefaults.standard.set(Self.recoveryEntry(current), forKey: Self.defaultsKey)
        }
        guard let session else { return }
        let target = Float32(Audio.duck_level(Double(session.original)))
        fade(to: target, over: Audio.DUCK_FADE_DOWN) {}
    }

    func restore() {
        guard let session else { return }
        fade(to: session.original, over: Audio.DUCK_FADE_UP) { [weak self] in
            self?.finish()
        }
    }

    func restoreNow() {
        timer?.invalidate()
        timer = nil
        guard let session else { return }
        if let now = Self.volume(session.device),
           Audio.duck_should_restore(Double(now), Double(session.lastSet))
        {
            _ = Self.setVolume(session.device, session.original)
        }
        finish()
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        session = nil
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private func fade(to target: Float32, over duration: Double, then done: @escaping () -> Void) {
        timer?.invalidate()
        guard let start = session?.lastSet else { return }
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.015, repeats: true) { [weak self] timer in
            guard let self, var session = self.session else {
                timer.invalidate()
                return
            }
            guard let now = Self.volume(session.device),
                  Audio.duck_should_restore(Double(now), Double(session.lastSet))
            else {
                self.finish()
                return
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            let value = Float32(Audio.duck_fade(Double(start), Double(target), elapsed, duration))
            if Self.setVolume(session.device, value), let readBack = Self.volume(session.device) {
                session.lastSet = readBack
                self.session = session
                UserDefaults.standard.set(Self.recoveryEntry(session), forKey: Self.defaultsKey)
            }
            if elapsed >= duration {
                timer.invalidate()
                if self.timer === timer { self.timer = nil }
                done()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        timer.fire()
    }

    private static func recoveryEntry(_ session: Session) -> [String: Any]? {
        guard let uid = session.uid else { return nil }
        return ["uid": uid, "volume": session.original, "ducked": session.lastSet]
    }

    private func recoverAfterCrash() {
        guard let entry = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        guard let uid = entry["uid"] as? String,
              let volume = (entry["volume"] as? NSNumber)?.floatValue,
              let ducked = (entry["ducked"] as? NSNumber)?.floatValue,
              let device = Self.defaultOutput(), Self.uid(device) == uid,
              let now = Self.volume(device),
              Audio.duck_should_restore(Double(now), Double(ducked))
        else { return }
        _ = Self.setVolume(device, volume)
    }

    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func defaultOutput() -> AudioObjectID? {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static func uid(_ device: AudioObjectID) -> String? {
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func isSettable(_ device: AudioObjectID) -> Bool {
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(device, &volumeAddress, &settable) == noErr && settable.boolValue
    }

    private static func volume(_ device: AudioObjectID) -> Float32? {
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &volume) == noErr else { return nil }
        return volume
    }

    private static func setVolume(_ device: AudioObjectID, _ volume: Float32) -> Bool {
        var value = volume
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, size, &value) == noErr
    }
}
