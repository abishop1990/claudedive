import AVFoundation
import AppKit
import Carbon.HIToolbox
import CoreAudio
import ClaudediveCore
import Security
import Speech

// MARK: Global hotkeys

/// Carbon hotkeys work without extra permissions.
final class Hotkeys {
    private var actions: [UInt32: () -> Void] = [:]

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            Unmanaged<Hotkeys>.fromOpaque(context!).takeUnretainedValue().actions[id.id]?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// Control-Option plus the given key.
    func add(_ keyCode: Int, pressed: @escaping () -> Void) {
        let id = UInt32(actions.count + 1)
        actions[id] = pressed
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: OSType(0x43444956), id: id),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

// MARK: Sound

enum MacAudio {
    /// Whether another process is sending sound out where the microphone could hear it: a video, a
    /// call, a notification. Headphones don't count, and our own speech is left out, as we stop
    /// listening while we talk. Anything we can't find out counts as sound.
    static var othersArePlaying: Bool {
        guard #available(macOS 14.2, *) else { return true }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return true }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return true }
        return processes.contains { process in
            var address = address
            var value: UInt32 = 0
            var length = UInt32(MemoryLayout<UInt32>.size)
            address.mSelector = kAudioProcessPropertyIsRunningOutput
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &length, &value) == noErr, value != 0
            else { return false }
            address.mSelector = kAudioProcessPropertyPID
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &length, &value) == noErr else { return true }
            return pid_t(bitPattern: value) != getpid() && !playsOnlyToHeadphones(process)
        }
    }

    /// Goes by the devices this process is playing to, which needn't include the default output.
    private static func playsOnlyToHeadphones(_ process: AudioObjectID) -> Bool {
        let devices = list(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
        return !devices.isEmpty && devices.allSatisfy { device in
            AudioOutput.isHeadphones(
                transport: number(device, kAudioDevicePropertyTransportType),
                terminals: list(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
                    .map { number($0, kAudioStreamPropertyTerminalType) })
        }
    }

    private static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return [] }
        var items = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &items) == noErr else { return [] }
        return items
    }

    /// The input to record from: the system's, unless that one is passed over.
    static var input: AudioObjectID {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let selected = number(system, kAudioHardwarePropertyDefaultInputDevice)
        guard selected != kAudioObjectUnknown else { return selected }
        let inputs = list(system, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
            .filter { !list($0, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty }
            .map(device)
        let current = device(selected)
        if !MicrophoneChoice.avoids(current) { UserDefaults.standard.set(current.uid, forKey: "microphone") }
        return MicrophoneChoice.replacement(for: current, among: inputs,
                                            last: UserDefaults.standard.string(forKey: "microphone"))?.id
            ?? selected
    }

    private static func device(_ id: AudioObjectID) -> InputDevice {
        InputDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID),
                    transport: number(id, kAudioDevicePropertyTransportType))
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return "" }
        return value.map { $0.takeRetainedValue() as String } ?? ""
    }

    /// Zero, which no kind of headphones is, if it can't be read.
    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
    }
}

// MARK: Voice

/// Hands microphone buffers from the audio thread to whichever recognition request is current.
private final class AudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ new: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        defer { lock.unlock() }
        request?.endAudio()
        request = new
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        request?.append(buffer)
    }
}

/// Every audio engine call happens on this queue. CoreAudio can block for a long time while it binds
/// an input device, for instance while a permission prompt is open, and must not take the app with it.
private final class Microphone: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.claudedive.microphone")
    /// Replaced on every start: an engine pointed at one device doesn't go back to following another.
    private var engine = AVAudioEngine()
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var observer: NSObjectProtocol?
    private var watchingInputs = false

    func open(into sink: AudioSink, failed: @escaping @Sendable (String) -> Void) {
        queue.async {
            guard self.observer == nil else { return }
            // Plugging in headphones or switching input stops the engine. No delivery queue: the
            // engine must never be left waiting for us while we wait for it. Listening before the
            // start, as the engine can stop straight after it. Pointing an engine at a device also
            // posts this with the engine still running, and reopening then would go round for ever.
            self.observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
            ) { [weak self] _ in
                self?.queue.async {
                    guard let self, !self.engine.isRunning || MacAudio.input != self.device else { return }
                    self.reopen(sink, failed: failed)
                }
            }
            do { try self.start(sink) } catch {
                self.forget()
                failed("Could not start the microphone: \(error.localizedDescription)")
                return
            }
            self.watchInputs(sink, failed: failed)
        }
    }

    /// An engine held on one device says nothing when the system's choice moves, so ask CoreAudio.
    private func watchInputs(_ sink: AudioSink, failed: @escaping @Sendable (String) -> Void) {
        guard !watchingInputs else { return }
        watchingInputs = true
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(mSelector: selector,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue) {
                [weak self] _, _ in
                guard let self, self.observer != nil, MacAudio.input != self.device else { return }
                self.reopen(sink, failed: failed)
            }
        }
    }

    private func reopen(_ sink: AudioSink, failed: @escaping @Sendable (String) -> Void) {
        guard observer != nil else { return }
        halt()
        do { try start(sink) } catch { failed("The microphone changed and could not be reopened.") }
    }

    private func forget() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Does nothing unless open: merely asking for the input node makes CoreAudio bind a device.
    func close() {
        queue.async {
            guard self.observer != nil else { return }
            self.forget()
            self.halt()
        }
    }

    private func start(_ sink: AudioSink) throws {
        engine = AVAudioEngine()
        let input = engine.inputNode
        device = MacAudio.input
        if device != kAudioObjectUnknown && device != input.auAudioUnit.deviceID {
            try input.auAudioUnit.setDeviceID(device)
        }
        // The hardware's own format: the other side may still describe the device we moved off.
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw ToolError("No microphone is available.") }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in sink.append(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func halt() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
    }
}

/// Listens continuously once started. Each pause ends one request and begins the next.
@MainActor
final class Voice {
    var onPartial: (String) -> Void = { _ in }
    /// The request, and when its first words were heard.
    var onUtterance: (String, TimeInterval) -> Void = { _, _ in }
    /// Set while a prompt is showing, to note any sound a spoken answer could have come from.
    var watchSound = false { didSet { if watchSound != oldValue { lastSound = nil } } }
    private(set) var lastSound: TimeInterval?
    var onFailure: (String) -> Void = { _ in }
    private(set) var listening = false

    private let microphone = Microphone()
    private let recognizer = SFSpeechRecognizer()
    private let speaker = AVSpeechSynthesizer()
    private let sink = AudioSink()
    private var task: SFSpeechRecognitionTask?
    private var utterance = Utterance()
    private var timer: Timer?
    private var session = 0
    private var sessionStarted: TimeInterval = 0
    private var quietUntil: TimeInterval = 0
    private var said = ""
    private var retryAt: TimeInterval = 0
    private var quickFailures = 0

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start() {
        guard !listening else { return }
        listening = true
        quickFailures = 0
        SFSpeechRecognizer.requestAuthorization { status in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    guard self.listening, self.timer == nil else { return }
                    guard status == .authorized, granted else {
                        self.fail("Allow Microphone and Speech Recognition for Claudedive in System Settings.")
                        return
                    }
                    self.open()
                }
            }
        }
    }

    func stop() {
        listening = false
        timer?.invalidate()
        timer = nil
        discard()
        microphone.close()
    }

    func say(_ text: String) {
        // Don't transcribe our own voice.
        endSession()
        onPartial(utterance.text)
        said = text
        quietUntil = now + 2  // the synthesiser can be slow to start
        speaker.speak(AVSpeechUtterance(string: text))
    }

    func hush() {
        speaker.stopSpeaking(at: .immediate)
    }

    private func fail(_ message: String) {
        stop()
        onFailure(message)
    }

    private func open() {
        microphone.open(into: sink) { [weak self] message in
            Task { @MainActor in
                guard let self, self.listening else { return }
                self.fail(message)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func noteSound() {
        if watchSound && (speaker.isSpeaking || MacAudio.othersArePlaying) { lastSound = now }
    }

    private func tick() {
        guard listening else { return }
        noteSound()
        if speaker.isSpeaking { quietUntil = max(quietUntil, now + 0.8) }
        if now < quietUntil {
            endSession()
        } else if let text = utterance.take(at: now) {
            deliver(text)
        } else if task == nil {
            if now >= retryAt { beginSession() }
        } else if recognizer?.supportsOnDeviceRecognition == false, utterance.text.isEmpty,
                  now - sessionStarted > 50 {
            endSession()  // server recognition stops after about a minute
        }
    }

    private func deliver(_ text: String) {
        noteSound()
        let began = utterance.began
        discard()
        beginSession()
        // The end of our own reply, caught by the microphone. A "no" or "stop" is never thrown away.
        if began < quietUntil + 3, Utterance.isEcho(text, of: said), !Utterance.isNo(text) { return }
        onUtterance(text, began)
    }

    private func beginSession() {
        guard let recognizer, recognizer.isAvailable else {
            retryAt = now + 2
            return
        }
        session += 1
        let mine = session
        sessionStarted = now
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = ["Allow", "Don't allow"]  // short answers are easy to mishear
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        sink.set(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error?.localizedDescription
            Task { @MainActor in self?.received(mine, text, isFinal, failure) }
        }
    }

    private func received(_ from: Int, _ text: String?, _ isFinal: Bool, _ failure: String?) {
        guard listening, from == session, task != nil else { return }
        if let text, !text.isEmpty {
            quickFailures = 0
            noteSound()
            utterance.hear(text, at: now)
            onPartial(utterance.text)
        }
        guard isFinal || failure != nil else { return }
        // The end of a recogniser segment isn't the end of the request; the pause timer decides that.
        if !utterance.text.isEmpty {
            endSession()
            retryAt = now
            return
        }
        // Apple's recogniser refuses to run at all until Dictation (or Siri) is on; retrying won't help.
        if let failure, failure.contains("Dictation") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
            fail("Voice needs Dictation. Turn it on under System Settings → Keyboard → Dictation, then press the mic again.")
            return
        }
        // Silence ends a session with an error; only repeated instant ones mean something is wrong.
        quickFailures = now - sessionStarted < 1 ? quickFailures + 1 : 0
        endSession()
        retryAt = now + 0.5
        if quickFailures >= 5 { fail("Voice stopped: \(failure ?? "speech recognition keeps ending").") }
    }

    private func endSession() {
        session += 1
        sink.set(nil)
        task?.cancel()
        task = nil
        utterance.commit()
    }

    private func discard() {
        endSession()
        utterance = Utterance()
        onPartial("")
    }
}

// MARK: Credentials

enum Credentials {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.claudedive.app",
         kSecAttrAccount as String: "anthropic-api-key"]
    }

    static func save(_ key: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        if key.isEmpty { return true }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static var saved: String? {
        var item = query
        item[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }


    /// Keychain key, then ANTHROPIC_API_KEY, then an `ant auth login` profile.
    static func current() throws -> Credential {
        if let key = saved { return .apiKey(key) }
        if let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !key.isEmpty {
            return .apiKey(key)
        }
        // Apps launched from Finder don't inherit the shell's PATH.
        let home = NSHomeDirectory()
        let paths = ["/opt/homebrew/bin/ant", "/usr/local/bin/ant", "\(home)/.local/bin/ant", "\(home)/go/bin/ant"]
        if let ant = paths.first(where: FileManager.default.isExecutableFile) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: ant)
            process.arguments = ["auth", "print-credentials", "--access-token"]
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus == 0 && !token.isEmpty { return .bearer(token) }
        }
        throw APIError(status: 0, message: "No Claude credentials. Use “Set API Key…” in the menu bar.")
    }
}
