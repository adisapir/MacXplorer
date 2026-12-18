import Foundation
import CryptoKit

/// Website contract for the macOS-only, manually initiated updater.
nonisolated struct MacUpdateManifest: Codable, Equatable, Sendable {
    let version: String
    let downloadURL: URL
    let releaseDate: String
    let changelog: String
    let sha256: String

    func validate() throws {
        _ = try MacUpdateVersion(version)
        guard Self.isSecure(downloadURL), downloadURL.absoluteString == "https://doccolabs.com/downloads/maxplorer-\(version).dmg" else {
            throw MacUpdateError.invalidManifest("Unexpected MaXplorer disk image URL")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: releaseDate), formatter.string(from: date) == releaseDate,
              !changelog.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sha256.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw MacUpdateError.invalidManifest("Expected releaseDate YYYY-MM-DD, changelog, and lowercase SHA-256")
        }
    }

    static func isSecure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "doccolabs.com" && url.port == nil && url.user == nil && url.password == nil
    }
}

nonisolated struct MacUpdateVersion: Comparable, Sendable {
    let components: [Int]

    init(_ value: String) throws {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.allSatisfy({ Int($0) != nil }) else {
            throw MacUpdateError.invalidManifest("Invalid version: \(value)")
        }
        components = parts.compactMap { Int($0) }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

nonisolated enum MacUpdateError: LocalizedError {
    case invalidManifest(String)
    case http(Int)
    case invalidResponse
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let reason): return "Invalid update metadata: \(reason)"
        case .http(let status): return "Update server returned HTTP \(status)."
        case .invalidResponse: return "The update server returned an invalid response."
        case .checksumMismatch: return "The download could not be verified. Please download the update again."
        }
    }
}

/// No mutable delegate state: URLSession callbacks only forward progress to the main actor.
nonisolated private final class MacUpdateTransferDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let progress: @MainActor @Sendable (Double?) -> Void

    init(progress: @escaping @MainActor @Sendable (Double?) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(MacUpdateManifest.isSecure) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0
            ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil
        Task { @MainActor in progress(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

nonisolated struct MacUpdateClient: Sendable {
    static let manifestURL = URL(string: "https://doccolabs.com/downloads/maxplorer-update.json")!

    private func session(delegate: MacUpdateTransferDelegate) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 900
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    @concurrent
    func fetchManifest() async throws -> MacUpdateManifest {
        let session = session(delegate: MacUpdateTransferDelegate { _ in })
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: Self.manifestURL)
        try Self.validate(response)
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65_536 else { throw MacUpdateError.invalidManifest("Metadata exceeds 64 KiB") }
            data.append(byte)
        }
        let manifest = try JSONDecoder().decode(MacUpdateManifest.self, from: data)
        try manifest.validate()
        return manifest
    }

    @concurrent
    func download(_ manifest: MacUpdateManifest, to destination: URL,
                  progress: @escaping @MainActor @Sendable (Double?) -> Void) async throws -> URL {
        try manifest.validate()
        let session = session(delegate: MacUpdateTransferDelegate(progress: progress))
        defer { session.invalidateAndCancel() }
        let (temporaryURL, response) = try await session.download(from: manifest.downloadURL)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try Self.validate(response)
        try Task.checkCancellation()
        try Self.verifyChecksum(at: temporaryURL, expected: manifest.sha256)
        try Task.checkCancellation()
        // Write fresh bytes to the Save-panel-authorized destination. Moving or copying
        // the URLSession temporary file would preserve its no-user-consent quarantine.
        // Automatic quarantine stays enabled; no quarantine flags are removed or rewritten.
        let bytes = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
        try bytes.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        return destination
    }

    static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse,
              let url = response.url, MacUpdateManifest.isSecure(url) else {
            throw MacUpdateError.invalidResponse
        }
        guard response.statusCode == 200 else { throw MacUpdateError.http(response.statusCode) }
    }

    static func verifyChecksum(at url: URL, expected: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected else {
            throw MacUpdateError.checksumMismatch
        }
    }
}
