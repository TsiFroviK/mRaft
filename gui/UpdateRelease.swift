import CryptoKit
import Darwin
import Foundation

struct BuilderVersion: Comparable, CustomStringConvertible {
    private let parts: [Substring]

    init?(_ raw: String) {
        let fields = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ field in
            !field.isEmpty && (field == "0" || field.first != "0")
                && field.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        parts = fields
    }

    var description: String { parts.joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for (a, b) in zip(lhs.parts, rhs.parts) where a != b {
            return a.utf8.count == b.utf8.count ? a < b : a.utf8.count < b.utf8.count
        }
        return false
    }
}

private enum ReleaseError: LocalizedError {
    case network, rateLimit, metadata, download, destination

    var errorDescription: String? {
        switch self {
        case .network: return "Не удалось связаться с GitHub. Проверьте подключение к интернету."
        case .rateLimit: return "GitHub временно ограничил запросы. Повторите попытку позже."
        case .metadata: return "Не удалось проверить сведения о стабильном выпуске mRaft Builder."
        case .download: return "Не удалось проверить загруженный образ mRaft Builder."
        case .destination: return "Не удалось сохранить проверенный образ mRaft Builder."
        }
    }
}

struct BuilderRelease {
    let version: BuilderVersion
    private let url: URL
    private let size: Int
    private let digest: String

    private static let latest = URL(string: "https://api.github.com/repos/TsiFroviK/mRaft/releases/latest")!
    private static let filename = "mRaft-Builder-universal.dmg"
    private static let maxImageSize = 64 * 1024 * 1024

    private struct Metadata: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let published_at: Date
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
    }

    fileprivate init(metadata: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let release = try? decoder.decode(Metadata.self, from: metadata),
              !release.draft, !release.prerelease else { throw ReleaseError.metadata }
        let tag = release.tag_name
        let number = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let matches = release.assets.filter { $0.name == Self.filename }
        guard let version = BuilderVersion(number), matches.count == 1, let asset = matches.first,
              asset.state == "uploaded", (1...Self.maxImageSize).contains(asset.size),
              let checksum = asset.digest, checksum.hasPrefix("sha256:") else { throw ReleaseError.metadata }
        let hex = checksum.dropFirst(7)
        let expected = "https://github.com/TsiFroviK/mRaft/releases/download/\(tag)/\(Self.filename)"
        guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              asset.browser_download_url == expected, let url = URL(string: expected) else { throw ReleaseError.metadata }
        self.version = version
        self.url = url
        self.size = asset.size
        self.digest = String(hex)
    }

    // Both public operations deliver their completion on the main queue.
    static func fetchLatest(_ completion: @escaping (Result<BuilderRelease, Error>) -> Void) {
        GitHubRequest.fetch(latest, limit: 1024 * 1024, image: false) { result in
            let release = result.flatMap { bytes in Result { try BuilderRelease(metadata: bytes) } }
            DispatchQueue.main.async { completion(release) }
        }
    }

    func download(to destination: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        GitHubRequest.fetch(url, limit: size, image: true) { result in
            let saved = result.flatMap { bytes in
                Result<Void, Error> {
                    guard bytes.count == size,
                          SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest
                    else { throw ReleaseError.download }
                    guard destination.isFileURL else { throw ReleaseError.destination }
                    let path = destination.deletingLastPathComponent().appendingPathComponent(".mraft-update.XXXXXX")
                    var template = Array(path.path.utf8CString)
                    let descriptor = mkstemp(&template)
                    guard descriptor >= 0 else { throw ReleaseError.destination }
                    let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                    defer { unlink(temporary) }
                    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    do {
                        try handle.write(contentsOf: bytes)
                        try handle.close()
                    } catch { throw ReleaseError.destination }
                    guard renamex_np(temporary, destination.path, UInt32(RENAME_EXCL)) == 0
                    else { throw ReleaseError.destination }
                }
            }
            DispatchQueue.main.async { completion(saved) }
        }
    }
}

// Each request has its own serial delegate queue. Enforce the response limit as bytes arrive,
// including responses that omit Content-Length.
private final class GitHubRequest: NSObject, URLSessionDataDelegate {
    private let origin: URL
    private let limit: Int
    private let image: Bool
    private let completion: (Result<Data, Error>) -> Void
    private var bytes = Data()
    private var failure: ReleaseError?
    private var redirects = 0

    private init(origin: URL, limit: Int, image: Bool, completion: @escaping (Result<Data, Error>) -> Void) {
        self.origin = origin
        self.limit = limit
        self.image = image
        self.completion = completion
    }

    static func fetch(_ url: URL, limit: Int, image: Bool, completion: @escaping (Result<Data, Error>) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = image ? 180 : 45
        let delegate = GitHubRequest(origin: url, limit: limit, image: image, completion: completion)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue("mRaft-Builder", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(image ? "application/octet-stream" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        if !image { request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version") }
        session.dataTask(with: request).resume()
    }

    private func permits(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        if url == origin { return true }
        return image && url.scheme == "https" && url.host == "release-assets.githubusercontent.com"
            && url.user == nil && url.password == nil && url.port == nil && url.fragment == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard image, redirects < 3, permits(request.url) else {
            failure = image ? .download : .metadata
            completionHandler(nil)
            return
        }
        redirects += 1
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              permits(response.url), response.expectedContentLength <= Int64(limit) else {
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 403 || status == 429 { failure = .rateLimit }
            else { failure = image ? .download : .metadata }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard data.count <= limit - bytes.count else {
            failure = image ? .download : .metadata
            dataTask.cancel()
            return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if let failure = failure { completion(.failure(failure)) }
        else if error != nil { completion(.failure(ReleaseError.network)) }
        else { completion(.success(bytes)) }
    }
}
