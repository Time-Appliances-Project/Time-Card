// SPDX-License-Identifier: BSD-3-Clause
import Foundation
import CryptoKit
import Security

struct Pairing {
    let address: URL
    let fingerprint: String
    let token: String
    // A discovered address may narrow which code we accept. Never substitute
    // that address into a trusted code or send a token to an advertised URL.
    func matchesDirectHost(_ host: String) -> Bool {
        address.host == host && address.port == 9462
    }

    static func verified(_ text: String, direct: Bool = false, for host: String? = nil) async throws -> Pairing {
        let config = try Pairing(text)
        if direct && !CardHints.isPrivateHost(config.address.host ?? "") {
            throw StudioIssue("Use the code from a Windows Time Card on your private network.")
        }
        if let host, !config.matchesDirectHost(host) {
            throw StudioIssue("This code belongs to a different host. Copy the code from the selected PC.")
        }
        let snapshot = try await PinnedSession(config).fetch()
        if (direct || host != nil) && !snapshot.direct {
            throw StudioIssue("No direct Time Card found. For older hosts or gateways, choose Enter pairing code manually.")
        }
        try Task.checkCancellation()
        return config
    }

    init(_ value: String) throws {
        guard var parts = URLComponents(string:value.trimmingCharacters(in:.whitespacesAndNewlines)),
              parts.scheme == "https", parts.host != nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.path == "/v1/snapshot",
              let fragment = parts.fragment, fragment.range(of:"^[a-f0-9]{64}\\.[A-Za-z0-9_-]{43}$", options:.regularExpression) != nil
        else { throw StudioIssue("Paste the complete HTTPS pairing code from your gateway.") }
        parts.fragment = nil
        guard let url = parts.url else { throw StudioIssue("Invalid server address.") }
        address = url
        fingerprint = String(fragment.prefix(64))
        token = String(fragment.suffix(43))
    }
    static var query: [String: Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"org.opentimeserver.timecard.mobile",
         kSecAttrAccount as String:"gateway"]
    }
    static func save(_ text: String) throws {
        var data = query
        data[kSecValueData as String] = Data(text.utf8)
        data[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(data as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let change = [kSecValueData as String:Data(text.utf8)]
            status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        }
        if status != errSecSuccess { throw StudioIssue("Could not save the pairing in Keychain.") }
    }
    static func saved() -> String? {
        var filter = query
        filter[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(filter as CFDictionary,&data) == errSecSuccess,
              let value=data as? Data else { return nil }
        return String(data:value,encoding:.utf8)
    }
    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw StudioIssue("Could not delete the saved pairing.")
        }
    }
}

final class PinnedSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pairing: Pairing
    init(_ pairing: Pairing) { self.pairing = pairing }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive:challenge, completionHandler:completionHandler)
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == pairing.address.host, let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let cert = chain.first,
              SHA256.hash(data:SecCertificateCopyData(cert) as Data).map({String(format:"%02x",$0)}).joined() == pairing.fingerprint,
              SecTrustSetAnchorCertificates(trust, [cert] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust,true) == errSecSuccess,
              SecTrustEvaluateWithError(trust,nil)
        else { completionHandler(.cancelAuthenticationChallenge,nil); return }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }

    func fetch(view: CardViewRequest = .standard) async throws -> Snapshot {
        let data = try await request(view: view, atomic: false)
        return try JSONDecoder().decode(Snapshot.self, from: data).checked()
    }

    func readAtomic(card: String) async throws -> AtomicReading {
        let data = try await request(view: .standard, atomic: true)
        return try JSONDecoder().decode(AtomicReading.self, from: data).checked(for: card)
    }

    private func request(view: CardViewRequest, atomic: Bool) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate:self, delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: atomic ? pairing.address.deletingLastPathComponent().appendingPathComponent("sa53") : pairing.address)
        if atomic { req.httpMethod = "POST" }
        if view != .standard { req.setValue(view.rawValue, forHTTPHeaderField: "X-TimeCard-View") }
        req.setValue("Bearer " + pairing.token,forHTTPHeaderField:"Authorization")
        let (bytes, response) = try await session.bytes(for:req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            if (response as? HTTPURLResponse)?.statusCode == 429 { throw StudioIssue("Wait 10 seconds between SA53 reads.") }
            if atomic { throw StudioIssue("SA53 unavailable. Check the host option, UART 2 and other serial readers.") }
            throw StudioIssue("Gateway rejected the request. Check the pairing code.")
        }
        var payload = Data()
        for try await byte in bytes {
            guard payload.count < 512*1024 else { throw StudioIssue("Gateway response too large.") }
            payload.append(byte)
        }
        return payload
    }
}
