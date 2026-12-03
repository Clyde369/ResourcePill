import AudioToolbox
import CoreAudio
import Observation

/// The Mac's output volume (default device). Updates through CoreAudio listeners; never polls.
@MainActor @Observable final class SystemVolume {
    /// 0...1, or nil when the current output has no volume control (many HDMI and USB outputs).
    private(set) var level: Double?
    private(set) var isMuted = false

    @ObservationIgnored private var device = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let mute = address(kAudioDevicePropertyMute)
    private static let defaultOutput = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)

    func start() {
        stop()
        listen(AudioObjectID(kAudioObjectSystemObject), Self.defaultOutput) { [weak self] in self?.restartSoon() }
        var address = Self.defaultOutput
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var found = AudioObjectID(kAudioObjectUnknown)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &found)
        device = found
        listen(found, Self.volume) { [weak self] in self?.readSoon() }
        listen(found, Self.mute) { [weak self] in self?.readSoon() }
        read()
    }

    /// Notifications come in bursts: one look, a moment after the last.
    @ObservationIgnored private var pending: Task<Void, Never>?
    private func restartSoon() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.start() }
        }
    }
    @ObservationIgnored private var readPending = false
    private func readSoon() {
        guard !readPending else { return }
        readPending = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.readPending = false
            self?.read()
        }
    }

    func stop() {
        pending?.cancel()
        for (object, address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
        }
        listeners = []
    }

    /// Only call from a user's own slider or button.
    func set(_ value: Double) {
        var new = Float32(min(1, max(0, value)))
        var address = Self.volume
        guard AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &new) == noErr else { return }
        level = Double(new)
        if isMuted && new > 0 { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        var value: UInt32 = muted ? 1 : 0
        var address = Self.mute
        if AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr { isMuted = muted }
    }

    private func read() {
        var address = Self.volume
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var settable = DarwinBoolean(false)
        let ok = AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
            && AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr
        level = ok ? Double(value) : nil
        address = Self.mute
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        isMuted = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr && muted != 0
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ action: @escaping @MainActor () -> Void) {
        var copy = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { action() } }
        if AudioObjectAddPropertyListenerBlock(object, &copy, .main, block) == noErr { listeners.append((object, address, block)) }
    }

    /// Fake values for snapshots.
    func preview(level: Double?) { self.level = level }
}
