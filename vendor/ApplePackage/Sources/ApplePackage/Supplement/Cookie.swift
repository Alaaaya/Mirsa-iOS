//
//  Cookie.swift
//  ApplePackage
//
//  Created by qaq on 9/14/25.
//

import AsyncHTTPClient
import Foundation

public struct Cookie: Sendable, Codable, Equatable, Hashable {
    public var hostOnly: Bool? = nil
    public var name: String
    public var value: String
    public var path: String
    public var domain: String?
    public var expiresAt: TimeInterval?
    public var httpOnly: Bool
    public var secure: Bool

    public init(
        name: String,
        value: String,
        path: String,
        domain: String? = nil,
        expiresAt: TimeInterval? = nil,
        httpOnly: Bool,
        secure: Bool,
    ) {
        self.name = name
        self.value = value
        self.path = path
        self.domain = domain
        self.expiresAt = expiresAt
        self.httpOnly = httpOnly
        self.secure = secure
    }
}

public extension Cookie {
    init(copyFrom cookie: HTTPClient.Cookie) {
        let expires: TimeInterval? = if let maxAge = cookie.maxAge {
            Date().addingTimeInterval(.init(maxAge)).timeIntervalSince1970
        } else {
            nil
        }
        self.init(
            name: cookie.name,
            value: cookie.value,
            path: cookie.path,
            domain: cookie.domain,
            expiresAt: expires,
            httpOnly: cookie.httpOnly,
            secure: cookie.secure,
        )
    }
}

public extension [Cookie] {
    mutating func mergeCookies(_ cookies: [HTTPClient.Cookie]) {
        mergeScoped(cookies.map { Cookie(copyFrom: $0) })
    }

    /// Parse each header separately so Expires commas and repeated Set-Cookie survive.
    mutating func mergeResponseCookies(_ headers: [(String, String)], url: URL) {
        let incoming = headers.filter { $0.0.lowercased() == "set-cookie" }.flatMap { header -> [Cookie] in
            HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header.1], for: url).compactMap { parsed in
                let host = url.host?.lowercased() ?? ""
                let domain = parsed.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard !host.isEmpty, !domain.isEmpty,
                      host == domain || host.hasSuffix("." + domain),
                      domain == "apple.com" || domain.hasSuffix(".apple.com") else { return nil }
                var value = Cookie(name: parsed.name, value: parsed.value, path: parsed.path,
                    domain: domain, expiresAt: parsed.expiresDate?.timeIntervalSince1970,
                    httpOnly: parsed.isHTTPOnly, secure: parsed.isSecure)
                value.hostOnly = !header.1.split(separator: ";").dropFirst().contains {
                    $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("domain=")
                }
                if let age = parsed.properties?[.maximumAge] as? String, let seconds = Double(age) {
                    value.expiresAt = Date().timeIntervalSince1970 + seconds
                }
                return value
            }
        }
        mergeScoped(incoming)
    }

    private mutating func mergeScoped(_ incoming: [Cookie]) {
        func key(_ cookie: Cookie) -> String {
            cookie.name + "\n" + (cookie.domain ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) + "\n" + cookie.path
        }
        let now = Date().timeIntervalSince1970
        self.removeAll { $0.value.isEmpty || ($0.expiresAt.map { $0 <= now } ?? false) }
        for cookie in incoming {
            let index = firstIndex { key($0) == key(cookie) }
            if cookie.value.isEmpty || (cookie.expiresAt.map { $0 <= now } ?? false) {
                if let index { remove(at: index) }
            } else if let index { self[index] = cookie }
            else { append(cookie) }
        }
    }

    func buildCookieHeader(_ endpoint: URL) -> [(String, String)] {
        guard let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true),
              let requestHost = components.host
        else {
            return []
        }

        let requestPath = components.path.isEmpty ? "/" : components.path
        let validCookies = filterValidCookies(
            for: endpoint,
            components: components,
            requestHost: requestHost,
            requestPath: requestPath,
        )

        guard !validCookies.isEmpty else {
            return []
        }

        let cookieHeader = validCookies.joined(separator: "; ")
        return [("Cookie", cookieHeader)]
    }

    private func filterValidCookies(
        for endpoint: URL,
        components: URLComponents,
        requestHost: String,
        requestPath: String,
    ) -> [String] {
        var validCookies: [String] = []

        for cookie in self {
            guard !cookie.name.isEmpty, !cookie.value.isEmpty else { continue }
            guard isValidCookie(
                cookie,
                for: endpoint,
                components: components,
                requestHost: requestHost,
                requestPath: requestPath,
            ) else { continue }
            validCookies.append("\(cookie.name)=\(cookie.value)")
        }

        return validCookies
    }

    private func isValidCookie(
        _ cookie: Cookie,
        for _: URL,
        components: URLComponents,
        requestHost: String,
        requestPath: String,
    ) -> Bool {
        guard let cookieDomain = cookie.domain else { return false }
        if cookie.hostOnly == true {
            guard cookieDomain.lowercased() == requestHost.lowercased() else { return false }
        }
        do {
            guard matchesDomain(cookieDomain: cookieDomain, requestHost: requestHost) else {
                return false
            }
        }

        guard matchesPath(cookiePath: cookie.path, requestPath: requestPath) else {
            return false
        }

        if let expiresAt = cookie.expiresAt {
            guard expiresAt > Date().timeIntervalSince1970 else {
                return false
            }
        }

        if cookie.secure {
            guard components.scheme == "https" else { return false }
        }

        return true
    }

    private func matchesDomain(cookieDomain: String, requestHost: String) -> Bool {
        // RFC 6265 ignores a leading dot in Domain. Apple uses .apple.com
        // and .itunes.apple.com session cookies across the 2FA continuation.
        let domain = cookieDomain.lowercased()
        let normalizedCookieDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        guard !normalizedCookieDomain.isEmpty else { return false }
        let normalizedRequestHost = requestHost.lowercased()

        return false
            || normalizedRequestHost == normalizedCookieDomain
            || normalizedRequestHost.hasSuffix("." + normalizedCookieDomain)
    }

    private func matchesPath(cookiePath: String, requestPath: String) -> Bool {
        if cookiePath == "/" {
            return true
        }
        if requestPath == cookiePath {
            return true
        }
        guard requestPath.hasPrefix(cookiePath) else { return false }

        let nextIndex = cookiePath.endIndex
        if nextIndex < requestPath.endIndex {
            let nextChar = requestPath[nextIndex]
            return cookiePath.hasSuffix("/") || nextChar == "/"
        }

        return true
    }
}
