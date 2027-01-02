import Foundation
import CryptoKit

/// Bounded, credential-free downloads from the firmware release service.
/// Downloading never grants authority to install. The signed package is verified separately.
final class TimeStickFirmwareDownload: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let maximumPackageBytes = 4 * 1024 * 1024 + 17 * 1024
    static let maximumCatalogBytes = 1024 * 1024
    private let reviewConfiguration: URLSessionConfiguration?

    override init() { reviewConfiguration = nil; super.init() }
    init(reviewConfiguration: URLSessionConfiguration) { self.reviewConfiguration = reviewConfiguration; super.init() }

    static func allowedURL(_ value: String) -> URL? {
        guard value.utf8.count <= 1024, let parts = URLComponents(string: value),
              parts.scheme == "https", parts.host == "api.ispcs.app",
              parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath == parts.path,
              parts.path.hasPrefix("/v1/timestick/firmware/"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.path.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [45,47,95].contains($0) }),
              let url = parts.url else { return nil }
        return url
    }

    func fetch(url: String, kind: String) async throws -> [String: Any] {
        guard let address = Self.allowedURL(url), ["catalog", "package"].contains(kind) else {
            throw Self.failure("Invalid firmware service address.")
        }
        let limit = kind == "catalog" ? Self.maximumCatalogBytes : Self.maximumPackageBytes
        let configuration = (reviewConfiguration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(kind == "catalog" ? "application/json" : "application/octet-stream", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url == address, response.expectedContentLength <= Int64(limit) else {
            throw Self.failure("The firmware service did not return a valid download.")
        }
        var bytes = Data()
        bytes.reserveCapacity(min(limit, max(0, Int(response.expectedContentLength))))
        for try await byte in stream {
            try Task.checkCancellation()
            guard bytes.count < limit else { throw Self.failure("Firmware download exceeds the size limit.") }
            bytes.append(byte)
        }
        guard !bytes.isEmpty else { throw Self.failure("The firmware download is empty.") }
        return ["bytesBase64": bytes.base64EncodedString(), "size": bytes.count,
                "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()]
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TimeStickFirmware", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
