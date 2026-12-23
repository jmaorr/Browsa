#if os(macOS)
import AppKit
import AVFoundation
import CoreAudio
import WebKit
import BrowserEngine

/// `chrome.tabCapture` for sound: what's playing in Browsa, for an extension such as Shazam. WebKit has no
/// tab capture, so macOS's audio tap listens to WebKit's graphics process, which plays every page's sound,
/// and sends it over a native-messaging port named `browsa.tabaudio`. The compat script turns it into the
/// MediaStream the extension expects.
///
/// That process is shared by all tabs, so it's the sound of the whole of Browsa, not of one tab. Other apps
/// aren't in it, and nor is the microphone. macOS asks for permission the first time; until it's given (and
/// if it's refused) the tap delivers silence, with no error to tell the difference.
///
/// Only for an extension whose own manifest asks for `tabCapture`, and only from its button, as in Chrome:
/// while its popup is open, or just after a click.
///
/// Messages to the extension: `{type: "started", rate}`, `{type: "audio", data: <base64 of 16-bit mono>}`,
/// `{type: "error", reason}`. It stops by disconnecting.
@available(macOS 15.4, *)
@MainActor
final class ExtensionTabAudio {
    static let portName = "browsa.tabaudio"
    /// Listening now, by extension: one at a time each.
    private static var live: [String: ExtensionTabAudio] = [:]

    #if DEBUG
    static var listeners: [String] { live.keys.sorted() }
    #endif

    private let port: WKWebExtension.MessagePort
    private let extensionID: String
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "browsa.tabaudio", qos: .userInitiated)

    /// `pages`: the web views whose process plays the sound.
    static func accept(_ port: WKWebExtension.MessagePort, extensionID: String, pages: [WKWebView]) {
        live[extensionID]?.finish()
        let audio = ExtensionTabAudio(port: port, extensionID: extensionID)
        live[extensionID] = audio
        port.disconnectHandler = { [weak audio] _ in MainActor.assumeIsolated { audio?.finish(disconnect: false) } }
        Task { await audio.start(pages: pages) }
    }

    static func stop(for extensionID: String? = nil) {
        for (id, audio) in live where extensionID == nil || id == extensionID { audio.finish() }
    }

    private init(port: WKWebExtension.MessagePort, extensionID: String) {
        self.port = port
        self.extensionID = extensionID
    }

    private var isLive: Bool { Self.live[extensionID] === self }

    private func start(pages: [WKWebView]) async {
        // The process is known to the audio system once it has played something; the extension's own
        // audio, starting now, can be the first.
        var objects: [AudioObjectID] = []
        for _ in 0..<20 where objects.isEmpty {
            objects = Set(pages.compactMap(Self.graphicsProcess)).compactMap(Self.audioObject)
            if objects.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard isLive else { return }
        guard !objects.isEmpty else { return fail("Nothing is playing in Browsa") }
        do {
            try listen(to: objects)
        } catch {
            fail("Browsa couldn't listen to its own sound: \(error.localizedDescription)")
        }
    }

    private func listen(to objects: [AudioObjectID]) throws {
        let description = CATapDescription(monoMixdownOfProcesses: objects)
        description.name = "Browsa tab audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tap))

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        try Self.check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
        guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32, format.mSampleRate > 0 else {
            throw ExtensionBridges.error("an audio format it doesn't know")
        }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Browsa tab audio",
            kAudioAggregateDeviceUIDKey: "browsa.tabaudio." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))

        let rate = format.mSampleRate
        // Sent ten times a second.
        let chunks = Chunks(size: Int(rate / 10)) { [weak self] data in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.send(data) } }
        }
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { @Sendable _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = buffers.first, let data = first.mData else { return }
            let channels = max(1, Int(first.mNumberChannels))
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                              count: Int(first.mDataByteSize) / MemoryLayout<Float>.size)
            chunks.add(samples, every: channels)
        })
        try Self.check(AudioDeviceStart(device, proc))
        port.sendMessage(["type": "started", "rate": rate]) { _ in }
    }

    private func send(_ data: Data) {
        guard isLive else { return }
        port.sendMessage(["type": "audio", "data": data.base64EncodedString()]) { _ in }
    }

    private func fail(_ reason: String) {
        engineLog.error("tab audio: \(reason, privacy: .public)")
        port.sendMessage(["type": "error", "reason": reason]) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish() } }
        }
    }

    private func finish(disconnect: Bool = true) {
        if isLive { Self.live[extensionID] = nil }
        if device != kAudioObjectUnknown {
            AudioDeviceStop(device, proc)
            if let proc { AudioDeviceDestroyIOProcID(device, proc) }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        if disconnect, !port.isDisconnected { port.disconnect() }
    }

    /// Read-only SPI, asked only after checking it exists.
    private static func graphicsProcess(of web: WKWebView) -> pid_t? {
        guard web.responds(to: NSSelectorFromString("_gpuProcessIdentifier")),
              let pid = web.value(forKey: "_gpuProcessIdentifier") as? NSNumber, pid.int32Value > 0 else { return nil }
        return pid.int32Value
    }

    private static func audioObject(for pid: pid_t) -> AudioObjectID? {
        var pid = pid, object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    /// Gathers samples into even pieces of 16-bit sound. Only used on the tap's own queue.
    final class Chunks: @unchecked Sendable {
        private let size: Int
        private let ready: @Sendable (Data) -> Void
        private var waiting: [Int16] = []

        init(size: Int, ready: @escaping @Sendable (Data) -> Void) {
            self.size = max(1, size)
            self.ready = ready
            waiting.reserveCapacity(self.size)
        }

        /// The first of every `channels` samples: the tap mixes to mono, so there's normally only one.
        func add(_ samples: UnsafeBufferPointer<Float>, every channels: Int) {
            for i in stride(from: 0, to: samples.count, by: channels) {
                let x = samples[i]
                waiting.append(x.isFinite ? Int16(max(-1, min(1, x)) * 32767) : 0)
                if waiting.count == size {
                    ready(waiting.withUnsafeBytes { Data($0) })
                    waiting.removeAll(keepingCapacity: true)
                }
            }
        }
    }
}
#endif
