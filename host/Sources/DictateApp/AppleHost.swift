import AVFoundation
import AppKit
import FaberRuntime
import Foundation

/// Thin macOS platform host conforming to the compiler-generated `protocol FaberHost`.
/// Contains zero Dictate domain logic; every state transition and algorithm lives in `src/*.fab`.
final class AppleHost: NSObject, FaberHost, NSApplicationDelegate, NSMenuDelegate {
    private var appState: AppState?
    private var statusItem: NSStatusItem?
    private var statusMenuItem: NSMenuItem?
    private var statusRow: StatusRowView?
    private var overlay: Overlay?
    private lazy var recorder = AudioRecorder()
    private lazy var ducker = VolumeDucker()
    private let speechEngine = SpeechEngine()
    private var timers: [String: Timer] = [:]
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var debugDirs: [String: URL] = [:]

    // MARK: App lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        ensureGUI()
        do {
            let result = try FaberSermo.answer("@ianzepp/dictate:init")
            if let st = result as? AppState {
                appState = st
            }
        } catch {
            logStderr("dict:init failed: \(error)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let st = appState {
            _ = try? FaberSermo.answer("@ianzepp/dictate:will_terminate", opener: st)
        }
    }

    private func ensureGUI() {
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let row = StatusRowView()
            let rowItem = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
            rowItem.isEnabled = false
            rowItem.view = row
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            item.menu = menu
            statusItem = item
            statusRow = row
            statusMenuItem = rowItem
        }
        if overlay == nil {
            let ov = Overlay()
            ov.onClose = { [weak self] in
                guard let self, let st = self.appState else { return }
                _ = try? FaberSermo.answer("@ianzepp/dictate:cancel", opener: st)
            }
            overlay = ov
            recorder.onLevel = { [weak self] level in
                guard let self, let st = self.appState else { return }
                _ = try? FaberSermo.answer("@ianzepp/dictate:audio_level", opener: LevelMsg(st: st, level: level))
            }
        }
    }

    // MARK: NSMenuDelegate & Actions

    func menuWillOpen(_ menu: NSMenu) {
        guard let st = appState else { return }
        _ = try? FaberSermo.answer(
            "@ianzepp/dictate:menu_action",
            opener: MenuActionMsg(st: st, action: "menu_open", payload: "")
        )
    }

    @objc private func togglePassesClicked() {
        guard let st = appState else { return }
        _ = try? FaberSermo.answer(
            "@ianzepp/dictate:menu_action",
            opener: MenuActionMsg(st: st, action: "toggle_passes", payload: "")
        )
    }

    @objc private func copyRecentClicked(_ sender: NSMenuItem) {
        guard let st = appState, let text = sender.representedObject as? String else { return }
        _ = try? FaberSermo.answer(
            "@ianzepp/dictate:menu_action",
            opener: MenuActionMsg(st: st, action: "copy_recent", payload: text)
        )
    }

    @objc private func quitClicked() {
        guard let st = appState else {
            NSApp.terminate(nil)
            return
        }
        _ = try? FaberSermo.answer(
            "@ianzepp/dictate:menu_action",
            opener: MenuActionMsg(st: st, action: "quit", payload: "")
        )
    }

    // MARK: FaberHost — OS, Foundation & Defaults

    func apple_os_home_dir() throws -> String {
        NSHomeDirectory()
    }

    func apple_os_env(_ arg: String) throws -> [String] {
        if let value = ProcessInfo.processInfo.environment[arg] {
            return [value]
        }
        return []
    }

    func apple_os_log(_ arg: String) throws {
        logStderr(arg)
    }

    func apple_fs_read_text(_ arg: String) throws -> [String] {
        guard FileManager.default.fileExists(atPath: arg),
              let content = try? String(contentsOfFile: arg, encoding: .utf8)
        else { return [] }
        return [content]
    }

    func apple_defaults_get_bool(_ arg: String) throws -> Bool {
        UserDefaults.standard.object(forKey: arg) as? Bool ?? false
    }

    func apple_defaults_set_bool(_ arg: Apple.DefaultsBoolSet) throws {
        UserDefaults.standard.set(arg.value, forKey: arg.key)
    }

    // MARK: FaberHost — Debug Trail

    func apple_debug_begin_trail() throws -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date()) + "-" + UUID().uuidString
        let dir = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Logs/DictateFaber/debug", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            debugDirs[stamp] = dir
            return [stamp]
        } catch {
            return []
        }
    }

    func apple_debug_write_text(_ arg: Apple.DebugWriteText) throws {
        guard let dir = debugDirs[arg.stamp] else { return }
        try? Data(arg.text.utf8).write(to: dir.appendingPathComponent(arg.name), options: .atomic)
    }

    func apple_debug_write_bytes(_ arg: Apple.DebugWriteBytes) throws {
        guard let dir = debugDirs[arg.stamp] else { return }
        try? Data(arg.data).write(to: dir.appendingPathComponent(arg.name), options: .atomic)
    }

    // MARK: FaberHost — TCC Permissions

    func apple_permissions_prompt_accessibility() throws {
        PasteboardPutter.promptForAccessibility()
    }

    func apple_permissions_request_microphone() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            DispatchQueue.main.async { [weak self] in
                guard let self, let st = self.appState else { return }
                _ = try? FaberSermo.answer("@ianzepp/dictate:mic_permission", opener: BoolMsg(st: st, value: true))
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, let st = self.appState else { return }
                    _ = try? FaberSermo.answer("@ianzepp/dictate:mic_permission", opener: BoolMsg(st: st, value: granted))
                }
            }
        default:
            DispatchQueue.main.async { [weak self] in
                guard let self, let st = self.appState else { return }
                _ = try? FaberSermo.answer("@ianzepp/dictate:mic_permission", opener: BoolMsg(st: st, value: false))
            }
        }
    }

    func apple_permissions_request_speech() throws {
        speechEngine.requestAuthorization { [weak self] in
            try? self?.apple_speech_request_status()
        }
    }

    // MARK: FaberHost — Global Input Monitoring & Modifiers

    func apple_input_arm_modifier_monitor() throws -> Bool {
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.deliverFlags(event)
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.deliverFlags(event)
                return event
            }
        }
        return globalMonitor != nil
    }

    private func deliverFlags(_ event: NSEvent) {
        guard let st = appState else { return }
        let code = Int(event.keyCode)
        let flags = Int(bitPattern: event.modifierFlags.rawValue)
        _ = try? FaberSermo.answer("@ianzepp/dictate:flags_changed", opener: FlagsMsg(st: st, key_code: code, flags: flags))
    }

    func apple_input_modifier_flags() throws -> Int {
        Int(bitPattern: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
    }

    // MARK: FaberHost — AVAudioEngine & CoreAudio Volume Ducking

    func apple_audio_record_start() throws -> [String] {
        do {
            try recorder.start()
            return []
        } catch {
            return [error.localizedDescription]
        }
    }

    func apple_audio_record_stop() throws -> [Int] {
        (try? recorder.stopSamples()) ?? []
    }

    func apple_audio_record_cancel() throws {
        recorder.cancel()
    }

    func apple_audio_duck() throws {
        ducker.duck()
    }

    func apple_audio_restore() throws {
        ducker.restore()
    }

    func apple_audio_restore_now() throws {
        ducker.restoreNow()
    }

    // MARK: FaberHost — Clipboard & Synthetic Paste

    func apple_pasteboard_set_text(_ arg: String) throws {
        PasteboardPutter.copy(arg)
    }

    func apple_pasteboard_paste(_ arg: String) throws -> Bool {
        PasteboardPutter.paste(arg)
    }

    // MARK: FaberHost — App Lifecycle, Timers, Menubar & Overlay

    func apple_app_set_policy(_ arg: String) throws {
        switch arg {
        case "accessory": NSApp.setActivationPolicy(.accessory)
        case "prohibited": NSApp.setActivationPolicy(.prohibited)
        default: NSApp.setActivationPolicy(.regular)
        }
    }

    func apple_app_start_timer(_ arg: Apple.TimerStart) throws {
        timers[arg.name]?.invalidate()
        let name = arg.name
        timers[name] = Timer.scheduledTimer(withTimeInterval: max(0.05, arg.interval_secs), repeats: true) { [weak self] _ in
            guard let self, let st = self.appState else { return }
            _ = try? FaberSermo.answer("@ianzepp/dictate:timer", opener: TimerMsg(st: st, name: name))
        }
    }

    func apple_app_stop_timer(_ arg: String) throws {
        timers[arg]?.invalidate()
        timers.removeValue(forKey: arg)
    }

    func apple_app_quit() throws {
        NSApp.terminate(nil)
    }

    func apple_macos_menubar_set_symbol(_ arg: String) throws {
        ensureGUI()
        let image = NSImage(systemSymbolName: arg, accessibilityDescription: "Dictate")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    func apple_macos_menubar_set_status(_ arg: Apple.StatusCard) throws {
        ensureGUI()
        statusMenuItem?.title = arg.title
        let style = StatusStyle(rawValue: arg.style) ?? .ready
        statusRow?.show(style, title: arg.title, detail: arg.detail)
    }

    func apple_macos_menubar_set_menu(_ arg: Apple.MenuState) throws {
        ensureGUI()
        guard let menu = statusItem?.menu, let statusMenuItem else { return }
        menu.removeAllItems()
        menu.addItem(statusMenuItem)
        if !arg.recent.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem()
            header.attributedTitle = NSAttributedString(
                string: "Recent · click to copy",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            header.isEnabled = false
            menu.addItem(header)
            for text in arg.recent {
                let item = NSMenuItem(title: "", action: #selector(copyRecentClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = text
                item.view = RecentTranscriptView(text: text)
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let passes = NSMenuItem(title: "Two-pass cleanup", action: #selector(togglePassesClicked), keyEquivalent: "")
        passes.target = self
        passes.state = arg.two_pass ? .on : .off
        menu.addItem(passes)
        let quit = NSMenuItem(title: "Quit Dictate", action: #selector(quitClicked), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    func apple_macos_overlay_show(_ arg: Apple.OverlayReq) throws {
        ensureGUI()
        overlay?.show(mode: arg.mode, text: arg.text)
    }

    func apple_macos_overlay_level(_ arg: Double) throws {
        overlay?.level(arg)
    }

    func apple_macos_overlay_dismiss() throws {
        overlay?.dismiss()
    }

    // MARK: FaberHost — Speech.framework & URLSession HTTP Cleanup

    func apple_speech_configure(_ arg: Apple.SpeechConfigReq) throws {
        speechEngine.configure(arg)
    }

    func apple_speech_request_status() throws {
        speechEngine.checkStatus { [weak self] speechState, speechDetail, cleanupState, cleanupDetail in
            guard let self, let st = self.appState else { return }
            _ = try? FaberSermo.answer(
                "@ianzepp/dictate:health_update",
                opener: HealthMsg(
                    st: st,
                    speech_state: speechState,
                    speech_detail: speechDetail,
                    cleanup_state: cleanupState,
                    cleanup_detail: cleanupDetail
                )
            )
        }
    }

    func apple_speech_recognize(_ arg: Apple.RecognizeReq) throws {
        let session = arg.session
        speechEngine.recognize(wavBytes: arg.wav, language: arg.language) { [weak self] ok, text, error in
            guard let self, let st = self.appState else { return }
            _ = try? FaberSermo.answer(
                "@ianzepp/dictate:recognition_done",
                opener: RecogDoneMsg(st: st, session: session, ok: ok, text: text, error: error)
            )
        }
    }

    func apple_speech_cancel() throws {
        speechEngine.cancel()
    }

    func apple_http_cleanup_complete(_ arg: Apple.CleanupHttpReq) throws {
        let session = arg.session
        let chunkIdx = arg.chunk_index
        speechEngine.completeCleanup(req: arg) { [weak self] ok, response, unreachable, error in
            guard let self, let st = self.appState else { return }
            _ = try? FaberSermo.answer(
                "@ianzepp/dictate:cleanup_chunk_done",
                opener: ChunkDoneMsg(
                    st: st,
                    session: session,
                    chunk_index: chunkIdx,
                    ok: ok,
                    response: response,
                    unreachable: unreachable,
                    error: error
                )
            )
        }
    }
}

func logStderr(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}
