import Foundation
#if canImport(AirliftFFI)
import AirliftFFI
#endif

/// Reuses the native pinned transport for inert add-ons; IPA imports also run IPAValidator.
/// Fresh token per request. No URLSession fallback, cookies, proxy or LAN access.
enum SigningRecipeDownload {
    #if canImport(AirliftFFI)
    private final class Cancellation: @unchecked Sendable {
        let pointer = al_discovery_cancel_new()
        deinit { al_discovery_cancel_free(pointer) }
        func cancel() { al_discovery_cancel(pointer) }
    }
    #endif

    static func addon(_ url: URL, destination: URL) async throws {
        _ = try SigningRecipe.publicURL(url.absoluteString, extensions: ["dylib", "deb", "zip"])
        try Task.checkCancellation()
        #if canImport(AirliftFFI)
        let token = Cancellation()
        guard token.pointer != nil else { throw SigningRecipe.Failure.invalid }
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    let error = url.absoluteString.withCString { source in
                        destination.path.withCString { path in
                            al_discovery_download(source, path, 150 * 1024 * 1024, 300, token.pointer)
                        }
                    }
                    if let error {
                        let message = String(cString: error)
                        al_string_free(error)
                        continuation.resume(throwing: DiscoveryDownloader.Failure.network(message))
                    } else { continuation.resume() }
                }
            }
        }, onCancel: { token.cancel() })
        try Task.checkCancellation()
        #else
        throw DiscoveryDownloader.Failure.unsafe("Pinned download transport is unavailable.")
        #endif
    }
}
