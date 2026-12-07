import AppKit
import Darwin
import SwiftUI

private enum Architecture: String, CaseIterable {
    case arm64
    case x86_64

    var title: String { self == .arm64 ? "Apple silicon" : "Intel (x86_64)" }

    static var host: Self {
        var supported: Int32 = 0
        var size = MemoryLayout.size(ofValue: supported)
        // The hardware flag also identifies Apple silicon under Rosetta.
        if sysctlbyname("hw.optional.arm64", &supported, &size, nil, 0) == 0,
           supported == 1 { return .arm64 }
        #if arch(arm64)
        return .arm64
        #else
        return .x86_64
        #endif
    }
}

private final class Builder: ObservableObject {
    @Published var source: String
    @Published var fmod: String
    @Published var architecture = Architecture.host
    @Published private(set) var running = false
    @Published private(set) var installingUpdate = false
    @Published private(set) var updateStatus: String?
    @Published private(set) var log = ""
    @Published private(set) var outcome: String?
    var didChangeBusy: ((Bool) -> Void)?

    init() {
        let last = UserDefaults.standard.string(forKey: "sourceFolder") ?? ""
        let steam = NSHomeDirectory() + "/Library/Application Support/Steam/steamapps/common/Raft"
        source = [last, steam].first(where: Self.hasGame) ?? ""
        let candidates = [ProcessInfo.processInfo.environment["FMOD_UNITY_PACKAGE"],
                          UserDefaults.standard.string(forKey: "fmodPackage"),
                          NSHomeDirectory() + "/Downloads/fmodstudio20215.unitypackage"]
        fmod = candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) } ?? ""
    }

    private static func hasGame(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let files = FileManager.default
        var isFolder: ObjCBool = false
        return files.isReadableFile(atPath: url.appendingPathComponent("Raft.exe").path)
            && files.fileExists(atPath: url.appendingPathComponent("Raft_Data").path, isDirectory: &isFolder)
            && isFolder.boolValue
    }

    var valid: Bool { Self.hasGame(source) }
    var busy: Bool { running || installingUpdate }

    func setUpdateStatus(_ status: String?, installing: Bool = false) {
        let wasBusy = busy
        updateStatus = status
        installingUpdate = installing
        if busy != wasBusy { didChangeBusy?(busy) }
    }

    func clearResult() {
        guard !busy else { return }
        outcome = nil
        log = ""
    }

    func choose(in window: NSWindow?, audioPackage: Bool = false) {
        guard !busy, let window = window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = audioPackage
        panel.allowsMultipleSelection = false
        panel.prompt = "Выбрать"
        panel.message = audioPackage ? "Выберите .unitypackage или папку FMOD for Unity 2.02.15." :
            "Выберите папку с Raft.exe и Raft_Data."
        if valid && !audioPackage { panel.directoryURL = URL(fileURLWithPath: (source as NSString).expandingTildeInPath) }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url {
                if audioPackage { self.fmod = url.path } else { self.source = url.path }
            }
        }
    }

    func build() {
        guard valid, !busy else { return }
        log = ""
        outcome = nil
        guard let recipe = Bundle.main.resourceURL?.appendingPathComponent("Recipe"),
              FileManager.default.isExecutableFile(atPath: recipe.appendingPathComponent("build.sh").path)
        else {
            outcome = "Не найден исполняемый файл сборщика build.sh."
            return
        }
        let path = (source as NSString).expandingTildeInPath
        let task = Process()
        task.executableURL = recipe.appendingPathComponent("build.sh")
        var args = ["--source", path, "--arch", architecture.rawValue]
        if !fmod.isEmpty { args += ["--fmod", (fmod as NSString).expandingTildeInPath] }
        task.arguments = args
        task.currentDirectoryURL = recipe
        // Finder starts apps with a shorter PATH than Terminal.
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin"
        env["PYTHONUNBUFFERED"] = "1"
        task.environment = env
        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
        } catch {
            outcome = "Не удалось запустить сборщик."
            log = error.localizedDescription
            return
        }
        UserDefaults.standard.set(path, forKey: "sourceFolder")
        UserDefaults.standard.set(fmod, forKey: "fmodPackage")
        running = true
        didChangeBusy?(true)
        // Read to EOF before reporting completion so the last diagnostic stays visible.
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = pipe.fileHandleForReading
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                // LF/CR are also UTF-8 character boundaries. Keep partial lines between reads.
                if let delimiter = pending.lastIndex(where: { $0 == 10 || $0 == 13 }) {
                    self.publish(pending[...delimiter])
                    pending.removeSubrange(...delimiter)
                } else if pending.count > 65536 {
                    self.publish(pending)
                    pending.removeAll(keepingCapacity: true)
                }
            }
            self.publish(pending)
            task.waitUntilExit()
            let status = task.terminationStatus
            DispatchQueue.main.async {
                self.running = false
                self.outcome = status == 0 ? "Сборка завершена." : "Ошибка сборки (код \(status))."
                self.didChangeBusy?(false)
            }
        }
    }

    private func publish(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        let message = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        DispatchQueue.main.sync {
            self.log.append(message)
            if self.log.utf8.count > 96 * 1024 {
                self.log = String(self.log.suffix(48 * 1024))
            }
        }
    }
}

private struct LogView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        guard let body = scroll.documentView as? NSTextView else { return scroll }
        body.isEditable = false
        body.isSelectable = true
        body.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        body.textContainerInset = NSSize(width: 8, height: 7)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let body = scroll.documentView as? NSTextView, body.string != text else { return }
        let atBottom = scroll.contentView.bounds.maxY >= body.bounds.maxY - 5
        body.string = text
        if atBottom { body.scrollToEndOfDocument(nil) }
    }
}

private struct BuilderView: View {
    @ObservedObject var model: Builder
    @State private var advanced = false

    private var status: String {
        if let message = model.updateStatus { return message }
        if model.running { return "Идёт сборка…" }
        if let message = model.outcome { return message }
        if model.source.isEmpty { return "Выберите папку игры." }
        return model.valid ? "Готово к сборке" : "В папке нужны Raft.exe и Raft_Data."
    }

    private var sidebar: some View {
        VStack(spacing: 17) {
            Image(systemName: NSImage(systemSymbolName: "water.waves", accessibilityDescription: nil) == nil ?
                  "drop.fill" : "water.waves")
                .font(.system(size: 36, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 68, height: 68)
                .background(LinearGradient(gradient: Gradient(colors: [
                    Color(red: 0.14, green: 0.72, blue: 0.74),
                    Color(red: 0.06, green: 0.36, blue: 0.48)
                ]), startPoint: .topLeading, endPoint: .bottomTrailing))
                .cornerRadius(16)
                .accessibilityHidden(true)
            Text("mRaft").font(.system(size: 23, weight: .semibold))
            Spacer()
        }
        .padding(.top, 77)
        .frame(width: 162)
        .background(Color(NSColor.controlBackgroundColor))
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 15) {
                Text("Сборка Raft").font(.system(size: 27, weight: .bold))
                    .padding(.bottom, 6)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Папка игры для Windows").fontWeight(.semibold)
                    HStack {
                        TextField("…/steamapps/common/Raft", text: $model.source)
                            .accessibilityLabel("Папка игры для Windows")
                        Button("Выбрать…") { model.choose(in: NSApp.keyWindow) }
                    }
                }
                .disabled(model.busy)
                DisclosureGroup("Дополнительные параметры", isExpanded: $advanced) {
                    Picker("Архитектура", selection: $model.architecture) {
                        ForEach(Architecture.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(PopUpButtonPickerStyle())
                    .frame(maxWidth: 265, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    HStack {
                        TextField("FMOD for Unity 2.02.15", text: $model.fmod)
                            .accessibilityLabel("Путь к пакету FMOD for Unity")
                        Button("Выбрать…") { model.choose(in: NSApp.keyWindow, audioPackage: true) }
                    }
                }
                .disabled(model.busy)
                if model.running || !model.log.isEmpty {
                    LogView(text: model.log)
                        .accessibilityLabel("Журнал сборки")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Spacer() }
                HStack(spacing: 8) {
                    if model.running || model.updateStatus != nil {
                        ProgressView().controlSize(.small).scaleEffect(0.75)
                    }
                    Text(status)
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    Button("Собрать") { model.build() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.busy || !model.valid)
                }
            }
            .padding(28)
            .padding(.top, 19)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onChange(of: model.source) { _ in model.clearResult() }
        .onChange(of: model.architecture) { _ in model.clearResult() }
        .onChange(of: model.fmod) { _ in model.clearResult() }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private static let skippedVersion = "skippedUpdateVersion"
    private static let releasesPage = URL(string: "https://github.com/TsiFroviK/mRaft/releases/latest")!

    let model = Builder()
    var window: NSWindow?
    private var checkingUpdate = false
    private var pendingUpdate: (current: BuilderVersion, release: BuilderRelease)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        let update = appMenu.addItem(withTitle: "Проверить обновления…", action: #selector(checkForUpdatesFromMenu), keyEquivalent: "")
        update.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Завершить mRaft", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "mRaft", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "Правка")
        for (title, action, key) in [("Вырезать", "cut:", "x"), ("Скопировать", "copy:", "c"),
                                    ("Вставить", "paste:", "v"), ("Выбрать всё", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        menu.addItem(withTitle: "Правка", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 485),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "mRaft"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.contentMinSize = NSSize(width: 690, height: 405)
        w.contentView = NSHostingView(rootView: BuilderView(model: model))
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.didChangeBusy = { [weak self, weak w] busy in
            w?.standardWindowButton(.closeButton)?.isEnabled = !busy
            if !busy { self?.offerPendingUpdate() }
        }
        window = w
        checkForUpdates(manual: false)
    }

    @objc private func checkForUpdatesFromMenu() {
        checkForUpdates(manual: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        !checkingUpdate && !model.busy && window?.attachedSheet == nil
    }

    private func checkForUpdates(manual: Bool) {
        guard !checkingUpdate, !model.busy else { return }
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let current = BuilderVersion(value) else {
            if manual { showUpdateMessage("Не удалось проверить обновления", "Не удалось определить версию сборщика.") }
            return
        }
        checkingUpdate = true
        if manual { model.setUpdateStatus("Проверка обновлений…") }
        BuilderRelease.fetchLatest { [weak self] result in
            guard let self = self else { return }
            self.checkingUpdate = false
            if manual { self.model.setUpdateStatus(nil) }
            switch result {
            case .success(let release) where release.version > current:
                if manual || UserDefaults.standard.string(forKey: Self.skippedVersion) != release.version.description {
                    self.pendingUpdate = (current, release)
                    self.offerPendingUpdate()
                }
            case .success:
                if manual { self.showUpdateMessage("Установлена последняя версия", "mRaft Builder \(current)") }
            case .failure(let error):
                if manual { self.showUpdateMessage("Не удалось проверить обновления", error.localizedDescription, showReleases: true) }
            }
        }
    }

    private func offerPendingUpdate() {
        guard !model.busy, let window = window, window.isVisible, window.attachedSheet == nil,
              let update = pendingUpdate else { return }
        pendingUpdate = nil
        let alert = NSAlert()
        alert.messageText = "Доступно обновление mRaft Builder"
        alert.informativeText = "\(update.current) → \(update.release.version)\n\nСборщик установит обновление и перезапустится."
        alert.addButton(withTitle: "Обновить")
        alert.addButton(withTitle: "Позже").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Не напоминать")
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn:
                self.installUpdate(update.release)
            case .alertThirdButtonReturn:
                UserDefaults.standard.set(update.release.version.description, forKey: Self.skippedVersion)
            default:
                break
            }
        }
    }

    private func installUpdate(_ release: BuilderRelease) {
        guard !model.busy else { return }
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("mraft-update-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            showUpdateMessage("Не удалось подготовить обновление", error.localizedDescription, showReleases: true)
            return
        }

        model.setUpdateStatus("Загрузка обновления…", installing: true)
        let image = work.appendingPathComponent("mRaft-Builder-universal.dmg")
        let target = Bundle.main.bundleURL
        release.download(to: image) { result in
            switch result {
            case .failure(let error):
                try? FileManager.default.removeItem(at: work)
                self.finishFailedUpdate(error.localizedDescription)
            case .success:
                self.model.setUpdateStatus("Установка обновления…", installing: true)
                DispatchQueue.global(qos: .userInitiated).async {
                    let installation = Result {
                        try BuilderUpdateInstaller.install(image: image, version: release.version.description, at: target)
                    }
                    try? FileManager.default.removeItem(at: work)
                    DispatchQueue.main.async {
                        switch installation {
                        case .success(let installed): self.relaunchUpdate(installed, at: target)
                        case .failure(let error): self.finishFailedUpdate(error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func relaunchUpdate(_ installation: BuilderUpdateInstallation, at target: URL) {
        model.setUpdateStatus("Перезапуск сборщика…", installing: true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: target, configuration: configuration) { application, error in
            DispatchQueue.main.async {
                if let application = application, error == nil,
                   application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    installation.commit()
                    self.model.setUpdateStatus(nil)
                    NSApp.terminate(self)
                    return
                }
                do {
                    try installation.rollback()
                    self.finishFailedUpdate("Не удалось открыть новую версию. Предыдущая версия восстановлена.")
                } catch {
                    self.finishFailedUpdate(error.localizedDescription)
                }
            }
        }
    }

    private func finishFailedUpdate(_ detail: String) {
        model.setUpdateStatus(nil)
        showUpdateMessage("Не удалось установить обновление", detail, showReleases: true)
    }

    private func showUpdateMessage(_ title: String, _ detail: String, showReleases: Bool = false) {
        guard let window = window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "ОК")
        if showReleases { alert.addButton(withTitle: "Открыть выпуски") }
        alert.beginSheetModal(for: window) { response in
            if showReleases && response == .alertSecondButtonReturn { NSWorkspace.shared.open(Self.releasesPage) }
        }
    }

    func windowDidEndSheet(_ notification: Notification) {
        offerPendingUpdate()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !model.busy }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.busy { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }
}

@main
private struct MRaftBuilder {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
