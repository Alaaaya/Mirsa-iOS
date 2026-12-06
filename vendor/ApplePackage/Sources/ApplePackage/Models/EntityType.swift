//
//  EntityType.swift
//  ApplePackage
//
//  Created by qaq on 9/14/25.
//

import Foundation

public enum EntityType: String, Codable, CaseIterable, Hashable, Equatable, Identifiable, Sendable {
    public var id: Self {
        self
    }

    case iPhone
    case iPad
    case appleTV = "AppleTV"
    case mac = "Mac"
}

extension EntityType {
    var entityValue: String {
        switch self {
        case .iPhone:
            "software"
        case .iPad:
            "iPadSoftware"
        case .appleTV:
            "tvSoftware"
        case .mac:
            "macSoftware"
        }
    }

    var searchEntityValue: String {
        switch self {
        case .iPhone, .iPad, .mac:
            entityValue
        case .appleTV:
            "software,tvSoftware"
        }
    }

    var metadataPlatformValue: String {
        switch self {
        case .iPhone, .iPad:
            "enterprisestore"
        case .appleTV:
            "atv9"
        case .mac:
            "macappstore"
        }
    }
}
