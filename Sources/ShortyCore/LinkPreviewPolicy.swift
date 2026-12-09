import Foundation

/// Which links a preview may fetch.
///
/// Fetching a link is visiting it: the site sees the request, and a link
/// built to be visited once is spent by it. So only public web addresses are
/// read, never anything on this machine or the local network, and never a
/// link that looks like it carries a secret: a one-time token, a signature,
/// a reset or sign-in step. The last is a guess from the shape of the URL; a
/// link it misses still goes out, one it wrongly catches only loses its card.
public enum LinkPreviewPolicy {
    public static func allows(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }

        return isPublic(host: host) && !looksSecret(url)
    }

    // MARK: - Hosts

    static func isPublic(host rawHost: String) -> Bool {
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

        if let octets = ipv4Octets(unbracketed) {
            return isPublicIPv4(octets)
        }

        if unbracketed.contains(":") {
            return isPublicIPv6(unbracketed)
        }

        // A name without a dot only resolves inside some network or other.
        guard host.contains(".") else {
            return false
        }

        return !privateNameSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static let privateNameSuffixes = [
        "localhost", "local", "internal", "intranet", "lan", "home", "corp",
        "home.arpa", "localdomain",
    ]

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else {
            return nil
        }

        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            return nil
        }

        return octets
    }

    private static func isPublicIPv4(_ octets: [Int]) -> Bool {
        let (a, b) = (octets[0], octets[1])

        switch a {
        case 0, 10, 127:
            return false
        case 100 where (64...127).contains(b): // carrier-grade NAT
            return false
        case 169 where b == 254: // link-local
            return false
        case 172 where (16...31).contains(b):
            return false
        case 192 where b == 168:
            return false
        case 224...255: // multicast and reserved
            return false
        default:
            return true
        }
    }

    private static func isPublicIPv6(_ host: String) -> Bool {
        let address = host.split(separator: "%").first.map(String.init) ?? host

        // An IPv4 address carried in IPv6 answers to the IPv4 rules.
        if let lastColon = address.lastIndex(of: ":"),
           let octets = ipv4Octets(String(address[address.index(after: lastColon)...])) {
            return isPublicIPv4(octets)
        }

        let groups = address.split(separator: ":", omittingEmptySubsequences: true)
        guard let first = groups.first, let leading = UInt16(first, radix: 16) else {
            // `::` and `::1`: unspecified and loopback.
            return false
        }

        if groups.count == 1, address.hasPrefix("::") {
            return false
        }

        // fc00::/7 unique local, fe80::/10 link-local, ff00::/8 multicast.
        return leading & 0xFE00 != 0xFC00
            && leading & 0xFFC0 != 0xFE80
            && leading & 0xFF00 != 0xFF00
    }

    // MARK: - Secrets

    static func looksSecret(_ url: URL) -> Bool {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        let queryNames = (components?.queryItems ?? []).map { $0.name.lowercased() }
        if queryNames.contains(where: isSecretQueryName) {
            return true
        }

        let segments = url.path.lowercased().split(separator: "/").map(String.init)
        return segments.contains(where: isSecretPathSegment)
    }

    private static func isSecretQueryName(_ name: String) -> Bool {
        secretQueryNames.contains(name)
            || secretQueryFragments.contains { name.contains($0) }
    }

    private static let secretQueryNames: Set<String> = [
        "code", "key", "sig", "otp", "auth", "pass", "secret", "session",
        "sid", "ticket", "nonce", "jwt", "apikey", "api_key", "access_key",
    ]

    /// Matched inside longer names: `reset_token`, `X-Amz-Signature`,
    /// `X-Goog-Credential`, `password_reset`.
    private static let secretQueryFragments = [
        "token", "signature", "credential", "password", "secret",
    ]

    private static func isSecretPathSegment(_ segment: String) -> Bool {
        secretPathSegments.contains(segment)
            || secretPathPrefixes.contains { segment.hasPrefix($0) }
    }

    private static let secretPathSegments: Set<String> = [
        "login", "signin", "sign-in", "sign_in", "logout", "signout",
        "unsubscribe", "invite", "invitation", "accept", "approve",
        "authorize", "oauth", "callback", "sso", "otp", "2fa", "mfa",
    ]

    /// Matched at the start: `reset-password`, `verify-email`, `confirm_email`,
    /// `magic-link`, `activate`, `activation`.
    private static let secretPathPrefixes = [
        "reset", "verify", "verification", "confirm", "magic", "activat", "password",
    ]
}
