#!/usr/bin/env python3
"""Production startup restoration ownership, portable slow-decoder fixture."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
source=(root/'ios-app/AppViewModel.swift').read_text()
start=source.index('    private var cardThumbnailGeneration = UUID()')
end=source.index('    func clearAllCards()',start)
method=source[start:end]
stubs=r'''
import Foundation
final class UIImage: @unchecked Sendable {}
enum ImageEngine {
    static func safeImageFromData(_ data: Data, maxDimension: Double) -> UIImage? {
        Thread.sleep(forTimeInterval: 0.025)
        return UIImage()
    }
}
struct CardItem {
    let id: String
    var displayName: String?
    var paymentNetwork: String?
    var isSelected: Bool
    var isVerified: Bool
    var customImageData: Data? = nil
    var customImage: UIImage? = nil
    static func cleanCardId(_ raw: String) -> String? { raw }
}
@MainActor final class Harness {
    let storageKeys = ["mirsa-test-cards62"]
    static let dummyCardHashes: Set<String> = []
    var cards: [CardItem] = []
    nonisolated static func cardImagePath(for id: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("card62-"+id)
    }
'''
test=r'''
}
@main struct Check {
    @MainActor static func main() async throws {
        let ids=(0..<20).map(String.init)
        UserDefaults.standard.set(ids,forKey:"mirsa-test-cards62")
        defer { UserDefaults.standard.removeObject(forKey:"mirsa-test-cards62") }
        for id in ids { try Data([1,2,3]).write(to:Harness.cardImagePath(for:id)) }
        defer { for id in ids { try? FileManager.default.removeItem(at:Harness.cardImagePath(for:id)) } }
        let owner=Harness()
        owner.loadSavedCards()
        precondition(owner.cards.count==20 && owner.cards.allSatisfy { $0.customImage == nil })
        // A deletion and an image edit during decode must win over restoration.
        owner.cards.removeFirst()
        let edited=UIImage()
        owner.cards[0].customImage=edited
        owner.cards[0].customImageData=Data([99])
        var heartbeats=0
        for _ in 0..<400 {
            if owner.cards.last?.customImage != nil { break }
            heartbeats += 1
            try await Task.sleep(nanoseconds:5_000_000)
        }
        precondition(heartbeats>5,"main actor must run while images decode")
        precondition(owner.cards.count==19,"no resurrection")
        precondition(owner.cards.first?.customImage === edited,"no edit overwrite")
        precondition(owner.cards.last?.customImage != nil,"background result published")
        print("PASS card-startup62 immediate metadata, main-actor heartbeat during slow fixture decode, no resurrection/edit overwrite")
    }
}
'''
runner=shlex.split(os.environ.get('SWIFT_RUNNER',''))
with tempfile.TemporaryDirectory() as temp:
    swift,binary=Path(temp)/'check.swift',Path(temp)/'check'
    swift.write_text(stubs+method+test)
    subprocess.run(runner+['swiftc','-parse-as-library','-swift-version','5',str(swift),'-o',str(binary)],check=True,timeout=60)
    subprocess.run(runner+[str(binary)],check=True,timeout=20)
