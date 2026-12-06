//
//  Lookup.swift
//
//
//  Created by qaq on 2025/9/14.
//

import AsyncHTTPClient
import Foundation

public enum Lookup {
    private struct LookupResponse: Codable {
        var resultCount: Int
        var results: [Software]
    }

    public static func lookup(
        bundleID: String,
        countryCode: String,
        entityType: EntityType? = nil,
    ) async throws -> Software {
        let lookupResponse = try await fetchResponse(bundleID: bundleID, countryCode: countryCode, entityType: entityType)
        try ensure(lookupResponse.resultCount > 0, "no results found for bundle ID \(bundleID)")
        try ensure(lookupResponse.results.count == 1, "unexpected number of results: \(lookupResponse.resultCount)")

        return lookupResponse.results.first!
    }

    /// A decoded HTTP-200 empty catalogue is distinct from transport/decoding failure.
    public static func catalogContains(bundleID: String, appID: Int64, countryCode: String) async throws -> Bool {
        let response = try await fetchResponse(bundleID: bundleID, countryCode: countryCode, entityType: nil)
        try ensure(response.resultCount == response.results.count && response.results.count <= 1,
                   "Inconsistent catalogue response")
        return response.results.contains { $0.id == appID && $0.bundleID == bundleID }
    }

    private static func fetchResponse(bundleID: String, countryCode: String, entityType: EntityType?) async throws -> LookupResponse {
        let client = Configuration.makeHTTPClient(redirectConfiguration: .follow(max: 8, allowCycles: false))
        defer { _ = client.shutdown() }

        let request = try makeRequest(bundleID: bundleID, countryCode: countryCode, entityType: entityType)
        let response = try await client.execute(request: request).get()

        try ensure(response.status == .ok, "lookup request failed with status \(response.status.code)")

        guard var body = response.body,
              let data = body.readData(length: body.readableBytes)
        else {
            try ensureFailed("response body is empty")
        }

        let decoder = JSONDecoder()
        return try decoder.decode(LookupResponse.self, from: data)
    }

    private static func makeRequest(
        bundleID: String,
        countryCode: String,
        entityType: EntityType?,
    ) throws -> HTTPClient.Request {
        let url = try createLookupURL(bundleID: bundleID, countryCode: countryCode, entityType: entityType)
        return try .init(
            url: url.absoluteString,
            method: .GET,
            headers: .init([("User-Agent", Configuration.userAgent)]),
            body: .none,
        )
    }

    private static func createLookupURL(
        bundleID: String,
        countryCode: String,
        entityType: EntityType?,
    ) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "itunes.apple.com"
        comps.path = "/lookup"
        comps.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "country", value: countryCode),
            URLQueryItem(name: "entity", value: entityType?.entityValue ?? "software,iPadSoftware"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "media", value: "software"),
        ]
        return try comps.url.get()
    }
}
