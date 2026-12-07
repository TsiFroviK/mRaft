import Darwin
import Foundation

private struct InstallIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private let files = FileManager.default
private let bundleName = "mRaft Builder.app"

private func info(_ url: URL) throws -> [String: Any] {
    let file = url.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: file),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
          let values = plist as? [String: Any],
          values["CFBundlePackageType"] as? String == "APPL",
          values["CFBundleIdentifier"] as? String == "org.mraft.builder",
          values["CFBundleExecutable"] as? String == "mRaftBuilder" else {
        throw InstallIssue("Пакет приложения не принадлежит сборщику mRaft.")
    }
    return values
}

private func attributes(_ url: URL) throws -> stat {
    var result = stat()
    guard lstat(url.path, &result) == 0 else {
        throw InstallIssue("Не удалось проверить файл «\(url.lastPathComponent)».")
    }
    return result
}

private func fileType(_ value: stat) -> mode_t { value.st_mode & S_IFMT }

private func sameFile(_ url: URL, _ identity: stat) -> Bool {
    guard let current = try? attributes(url) else { return false }
    return current.st_dev == identity.st_dev && current.st_ino == identity.st_ino
}

private func resolved(_ url: URL) throws -> URL {
    guard let path = realpath(url.path, nil) else {
        throw InstallIssue("Не удалось определить путь к «\(url.lastPathComponent)».")
    }
    defer { free(path) }
    return URL(fileURLWithPath: String(cString: path))
}

private func privateDirectory(in parent: URL) throws -> URL {
    let url = parent.appendingPathComponent(".mraft-update-" + UUID().uuidString, isDirectory: true)
    guard mkdir(url.path, 0o700) == 0 else {
        throw InstallIssue("Не удалось создать временную папку в «\(parent.path)».")
    }
    return url
}

private func run(_ executable: String, _ arguments: [String], _ failure: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    let errors = Pipe()
    process.standardError = errors
    do { try process.run() } catch { throw InstallIssue(failure) }
    let output = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let detail = String(decoding: output.suffix(1600), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw InstallIssue(detail.isEmpty ? failure : failure + "\n" + detail)
    }
}

private func validateTree(_ app: URL) throws {
    guard fileType(try attributes(app)) == S_IFDIR else {
        throw InstallIssue("В образе отсутствует приложение mRaft Builder.")
    }
    let root = try resolved(app).path + "/"
    var failed = false
    guard let tree = files.enumerator(at: app, includingPropertiesForKeys: nil, options: [],
                                      errorHandler: { _, _ in failed = true; return false }) else {
        throw InstallIssue("Не удалось проверить содержимое обновления.")
    }
    for case let child as URL in tree {
        switch fileType(try attributes(child)) {
        case S_IFDIR, S_IFREG: break
        case S_IFLNK:
            guard try resolved(child).path.hasPrefix(root) else {
                throw InstallIssue("Ссылка внутри обновления ведёт за пределы приложения.")
            }
        default: throw InstallIssue("В приложении обнаружен неподдерживаемый тип файла.")
        }
    }
    guard !failed else { throw InstallIssue("Часть файлов обновления недоступна для проверки.") }
}

private func versionParts(_ value: String) -> [Int]? {
    let fields = value.split(separator: ".", omittingEmptySubsequences: false)
    guard !fields.isEmpty && fields.count <= 3 else { return nil }
    var result = [Int]()
    for field in fields {
        guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(field) else { return nil }
        result.append(number)
    }
    return result + Array(repeating: 0, count: 3 - result.count)
}

private func validateUpdate(_ app: URL, expected: String) throws {
    try validateTree(app)
    let values = try info(app)
    guard values["CFBundleShortVersionString"] as? String == expected else {
        throw InstallIssue("Версия приложения в образе не совпадает с версией выпуска.")
    }
    var requiredSystems: [Any] = []
    if let minimum = values["LSMinimumSystemVersion"] { requiredSystems.append(minimum) }
    if let overrides = values["LSMinimumSystemVersionByArchitecture"] {
        guard let byArchitecture = overrides as? [String: Any] else {
            throw InstallIssue("В обновлении неверно указаны системные требования.")
        }
        var arm: Int32 = 0
        var size = MemoryLayout.size(ofValue: arm)
        let isAppleSilicon = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        if let minimum = byArchitecture[isAppleSilicon ? "arm64" : "x86_64"] { requiredSystems.append(minimum) }
    }
    for minimum in requiredSystems {
        guard let value = minimum as? String, let parts = versionParts(value) else {
            throw InstallIssue("В обновлении неверно указана минимальная версия macOS.")
        }
        let os = OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(os) else {
            throw InstallIssue("Для этого обновления требуется macOS \(value) или новее.")
        }
    }
    for name in ["Contents/MacOS/mRaftBuilder", "Contents/Resources/Recipe/build.sh"] {
        let file = app.appendingPathComponent(name)
        guard fileType(try attributes(file)) == S_IFREG, files.isExecutableFile(atPath: file.path) else {
            throw InstallIssue("В обновлении отсутствует исполняемый файл «\(name)».")
        }
    }
    guard let architectures = Bundle(url: app)?.executableArchitectures,
          Set(architectures.map { $0.intValue }).isSuperset(of: [0x01000007, 0x0100000c]) else {
        throw InstallIssue("Обновление должно содержать сборщик для Apple silicon и Intel.")
    }
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", app.path],
            "Не удалось проверить подпись обновления.")
}

private func copyFromImage(_ image: URL, to candidate: URL) throws {
    let scratch = try privateDirectory(in: resolved(files.temporaryDirectory))
    let point = scratch.appendingPathComponent("image", isDirectory: true)
    defer {
        // Never recursively remove a mount point, including after an unsuccessful detach.
        _ = rmdir(point.path)
        _ = rmdir(scratch.path)
    }
    guard mkdir(point.path, 0o700) == 0 else {
        throw InstallIssue("Не удалось подготовить точку подключения образа.")
    }
    let parentDevice = try attributes(scratch).st_dev
    func mounted() -> Bool { (try? attributes(point).st_dev).map { $0 != parentDevice } == true }
    func detach() throws {
        guard mounted() else { return }
        do {
            try run("/usr/bin/hdiutil", ["detach", point.path], "Не удалось отключить образ обновления.")
        } catch {
            try run("/usr/bin/hdiutil", ["detach", "-force", point.path], "Не удалось отключить образ обновления.")
        }
    }
    do {
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-stdinpass",
                                    "-mountpoint", point.path, image.path],
                "Не удалось открыть образ обновления.")
        var volume = statfs()
        guard mounted(), statfs(point.path, &volume) == 0, (volume.f_flags & UInt32(MNT_RDONLY)) != 0 else {
            throw InstallIssue("Образ обновления не подключён в режиме чтения.")
        }
        let source = point.appendingPathComponent(bundleName, isDirectory: true)
        try validateTree(source)
        try run("/usr/bin/ditto", [source.path, candidate.path], "Не удалось скопировать обновление.")
    } catch {
        try detach()
        throw error
    }
    try detach()
}

// Lock the directory inode rather than an unlinkable lock file. Competing copies
// targeting this directory share it even after the live bundle changes names.
private final class InstallLock {
    let descriptor: Int32
    init(directory: URL) throws {
        let opened = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { throw InstallIssue("Папка приложения недоступна.") }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            close(opened)
            throw InstallIssue("Другое обновление уже использует папку приложения.")
        }
        descriptor = opened
    }
    deinit { close(descriptor) }
}

private func exchange(_ live: URL, _ staged: URL) throws {
    guard renamex_np(live.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
        throw InstallIssue("Не удалось атомарно заменить приложение. Проверьте права записи и файловую систему.")
    }
}

final class BuilderUpdateInstallation {
    private let mutex = NSLock()
    private var lease: InstallLock?
    private let live: URL
    private let backup: URL
    private let original: stat
    private let update: stat

    fileprivate init(live: URL, backup: URL, original: stat, update: stat, lease: InstallLock) {
        self.live = live
        self.backup = backup
        self.original = original
        self.update = update
        self.lease = lease
    }

    // Returns the retained backup location if cleanup needs manual attention.
    @discardableResult func commit() -> URL? {
        mutex.lock()
        defer { mutex.unlock() }
        guard lease != nil else { return nil }
        defer { lease = nil }
        guard sameFile(live, update), sameFile(backup, original) else { return backup }
        do { try files.removeItem(at: backup.deletingLastPathComponent()); return nil }
        catch { return backup }
    }

    func rollback() throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard lease != nil else { return }
        defer { lease = nil }
        guard sameFile(live, update), sameFile(backup, original) else {
            throw InstallIssue("Приложение перемещено. Предыдущая версия сохранена в «\(backup.path)».")
        }
        do { try exchange(live, backup) }
        catch { throw InstallIssue("Не удалось восстановить приложение. Предыдущая версия находится в «\(backup.path)».") }
        do { try files.removeItem(at: backup.deletingLastPathComponent()) }
        catch { throw InstallIssue("Предыдущая версия восстановлена. Временная копия осталась в «\(backup.path)».") }
    }

    deinit { try? rollback() }
}

enum BuilderUpdateInstaller {
    static func install(image: URL, version: String, at installedApp: URL) throws -> BuilderUpdateInstallation {
        guard image.isFileURL, installedApp.isFileURL, installedApp.pathExtension.lowercased() == "app",
              fileType(try attributes(image)) == S_IFREG, fileType(try attributes(installedApp)) == S_IFDIR,
              let targetVersion = versionParts(version) else {
            throw InstallIssue("Укажите файл образа и установленное приложение mRaft Builder.")
        }
        let live = try resolved(installedApp)
        let parent = live.deletingLastPathComponent()
        guard !live.pathComponents.contains("AppTranslocation"),
              access(parent.path, W_OK | X_OK) == 0, files.isWritableFile(atPath: live.path) else {
            throw InstallIssue("Для обновления перенесите mRaft Builder в доступную для записи папку приложений.")
        }
        let lease = try InstallLock(directory: parent)
        let original = try attributes(live)
        guard fileType(original) == S_IFDIR, sameFile(installedApp, original) else {
            throw InstallIssue("Путь к установленному приложению изменился.")
        }
        let current = try info(live)
        guard let old = current["CFBundleShortVersionString"] as? String, let installed = versionParts(old),
              installed.lexicographicallyPrecedes(targetVersion) else {
            throw InstallIssue("Установленная версия уже актуальна или её номер не распознан.")
        }
        let staging = try privateDirectory(in: parent)
        let candidate = staging.appendingPathComponent(bundleName, isDirectory: true)
        do {
            try copyFromImage(image, to: candidate)
            try validateUpdate(candidate, expected: version)
            let update = try attributes(candidate)
            guard sameFile(live, original), sameFile(installedApp, original), original.st_dev == update.st_dev else {
                throw InstallIssue("Путь к приложению изменился во время подготовки обновления.")
            }
            try exchange(live, candidate)
            return BuilderUpdateInstallation(live: live, backup: candidate, original: original, update: update, lease: lease)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }
}
