#!/usr/bin/env python3
"""Compile actual recipe/draft mapping and run bounded hostile fixtures. No network or signing."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
swiftc = os.environ.get('SWIFTC', 'swiftc')

def declaration(path, kind, name):
    text = (root/path).read_text()
    start = text.index(f'{kind} {name}')
    opening = text.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == '{') - (text[end] == '}')
        end += 1
    return text[start:end]

fixtures = r'''
import Foundation
@main struct Test {
    static func rejects(_ action: () throws -> Void) {
        do { try action(); fatalError("unsafe recipe accepted") } catch {}
    }
    @MainActor static func main() async throws {
        let id = UUID()
        let app = PersonalLibraryApp(name: "Original", bundleID: "org.example.original", version: "1.0")
        var draft = PersonalProjectDraft(name: "تطبيق تجريبي", bundleID: "org.example.custom", version: "2.4", outputFilename: "My App")
        draft.minimumOS = "16.0"; draft.exportExtension = "tipa"; draft.gameMode = .on
        draft.tweakIDs = [id]; draft.fileSharing = false; draft.removeWatchApp = true
        draft.signTestCopy = true; draft.executablePreflight = true; draft.backgroundLocation = true
        draft.directInjection = false; draft.fixDarkIcon = nil; draft.translateArabic = nil
        // These private fields must never leave the project, even if populated.
        draft.workspaceNote = "PRIVATE-note-password"; draft.testCopyOriginalID = "PRIVATE-receipt"
        draft.customEntitlementsName = "PRIVATE-filename"
        let recipe = try SigningRecipeProject.export(draft: draft, source: "https://downloads.example.com/App.ipa", addonURLs: ["https://cdn.example.com/Addon.deb"], originalBundleID: app.bundleID)
        precondition(recipe.options.flags.count == SigningRecipe.supportedFlags.count)
        precondition(recipe.options.flags["fixDarkIcon"] == false)
        precondition(recipe.options.flags["translateArabic"] == true) // effective saved translation preference
        precondition(recipe.options.flags["directInjection"] == false)
        let bytes = try recipe.encoded()
        let json = String(decoding: bytes, as: UTF8.self)
        for forbidden in ["PRIVATE", "workspaceNote", "testCopyOriginalID", "customEntitlementsName", "tweakIDs", "profileID", "password", "pairing", "udid", "certificate", "p12"] { precondition(!json.contains(forbidden)) }
        let decoded = try SigningRecipe.decode(bytes); precondition(decoded == recipe)
        let link = try recipe.shareLink()
        let linked = try SigningRecipe.decodeLink(link.absoluteString); precondition(linked == recipe)
        let newID = UUID()
        let restored = try SigningRecipeProject.draft(for: decoded, app: app, addonIDs: [newID])
        let reexport = try SigningRecipeProject.export(draft: restored, source: decoded.sourceIPAURL, addonURLs: decoded.addonURLs, originalBundleID: app.bundleID)
        precondition(reexport == recipe)
        precondition(restored.tweakIDs == [newID] && restored.recipeAddonURLs?[newID.uuidString] == recipe.addonURLs[0])
        precondition(restored.workspaceNote == nil && restored.testCopyOriginalID == nil && restored.additionalProfileIDs == nil)
        rejects { _ = try SigningRecipeProject.draft(for: recipe, app: app, addonIDs: []) }
        for raw in ["http://example.com/App.ipa", "https://user:password@example.com/App.ipa", "https://example.com/App.ipa?token=secret", "https://example.com/App.ipa#secret", "https://example.com:444/App.ipa", "https://127.0.0.1/App.ipa", "https://2130706433/App.ipa", "https://0x7f.1/App.ipa", "https://[::1]/App.ipa", "https://printer.local/App.ipa", "https://host.home.arpa/App.ipa", "https://localhost/App.ipa", "https://host./App.ipa", "https://a..com/App.ipa", "https://-a.com/App.ipa", "https://a.com-/App.ipa", "https://example.com/page.html", "https://example.com/App.ipa\n"] {
            rejects { _ = try SigningRecipe.publicURL(raw, extensions: ["ipa"]) }
        }
        var bad = recipe
        bad.schema = "mirsa.signing-recipe.v2"; rejects { _ = try bad.encoded() }
        bad = recipe; bad.options.flags["runShell"] = true; rejects { _ = try bad.encoded() }
        bad = recipe; bad.options.flags.removeValue(forKey:"adBlock"); rejects { _ = try bad.encoded() }
        bad = recipe; bad.options.flags["linkedDeviceNotifications"] = true; rejects { _ = try bad.encoded() }
        for filename in ["../app", "a/b", "a\\b", ".", "..", "", "bad\nname", String(repeating:"x",count:129)] {
            bad = recipe; bad.options.outputFilename = filename; rejects { _ = try bad.encoded() }
        }
        for bundleID in ["no-dot", ".a.b", "a..b", "a/b.c", String(repeating:"a",count:256)+".b"] {
            bad = recipe; bad.options.bundleID = bundleID; rejects { _ = try bad.encoded() }
        }
        bad = recipe; bad.options.minimumOS = "rm -rf"; rejects { _ = try bad.encoded() }
        bad = recipe; bad.addonURLs = Array(repeating:"https://example.com/T.deb",count:9); rejects { _ = try bad.encoded() }
        bad = recipe; bad.addonURLs += bad.addonURLs; rejects { _ = try bad.encoded() }
        bad = recipe; bad.addonURLs = ["https://example.com/file.sh"]; rejects { _ = try bad.encoded() }
        var object = try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
        object["password"] = "secret"
        rejects { _ = try SigningRecipe.decode(JSONSerialization.data(withJSONObject:object)) }
        object.removeValue(forKey:"password")
        var optionObject = object["options"] as! [String:Any]; optionObject["identity"] = "secret"; object["options"] = optionObject
        rejects { _ = try SigningRecipe.decode(JSONSerialization.data(withJSONObject:object)) }
        rejects { _ = try SigningRecipe.decode(Data(repeating:32,count:SigningRecipe.maximumBytes+1)) }
        for invalid in ["https://example.com/recipe", "mirsa://recipe?url=https://example.com", "mirsa://recipe/path#abc", "mirsa://user@recipe#abc", "mirsa://recipe#%", "mirsa://recipe#" + String(repeating:"A",count:SigningRecipe.maximumBytes*2)] {
            rejects { _ = try SigningRecipe.decodeLink(invalid) }
        }
        var local = draft; local.iconPNG = Data([1]); rejects { _ = try SigningRecipeProject.export(draft:local, source:recipe.sourceIPAURL, addonURLs:recipe.addonURLs, originalBundleID:app.bundleID) }
        local = draft; local.signingEntitlementPresets = .init(debugger:true); rejects { _ = try SigningRecipeProject.export(draft:local, source:recipe.sourceIPAURL, addonURLs:recipe.addonURLs, originalBundleID:app.bundleID) }
        local = draft; local.injectionMethods = ["id":"direct"]; rejects { _ = try SigningRecipeProject.export(draft:local, source:recipe.sourceIPAURL, addonURLs:recipe.addonURLs, originalBundleID:app.bundleID) }
        local = draft; local.tweakIDs = []; rejects { _ = try SigningRecipeProject.export(draft:local, source:recipe.sourceIPAURL, addonURLs:recipe.addonURLs, originalBundleID:app.bundleID) }
        let restorer = SigningRecipeRestorer()
        let created = try await restorer.restore(recipe)
        let library = PersonalAppsLibrary.shared
        let saved = try JSONDecoder().decode(PersonalProjectDraft.self, from: Data(contentsOf: library.draftURL(created)))
        precondition(saved.bundleID == recipe.options.bundleID && saved.signTestCopy == true)
        precondition(saved.tweakIDs.count == 1 && saved.workspaceNote == nil)
        precondition(!restorer.running && PortableBackup43Ownership.shared.active == 0)
        let firstCount = library.items.count
        library.failDraft = true
        do { _ = try await restorer.restore(recipe); fatalError("draft write should fail") } catch {}
        precondition(library.items.count == firstCount && library.items[created.id] != nil)
        precondition(!restorer.running && PortableBackup43Ownership.shared.active == 0)
        PersonalSigningOperation.shared.running = true
        do { _ = try await restorer.restore(recipe); fatalError("active signer accepted") } catch {}
        precondition(library.items.count == firstCount)
        try? FileManager.default.removeItem(at: library.root)
        print("PASS actual async restorer with isolated local service doubles, saved real draft, scoped new-project rollback, mutation release, busy signer rejection")
        print("PASS production schema, JSON/link roundtrip, actual draft option restoration, effective defaults, private data exclusion, hostile URLs/options, unknown keys, bounded files, unsupported local edits")
    }
}
'''
models='import Foundation\n'
for path, kind, name in [
    ('ios-app/Apps/PersonalProjectOptions.swift','enum','PersonalGameMode'),
    ('ios-app/Apps/PersonalProjectOptions.swift','struct','PersonalProjectDraft'),
    ('ios-app/Apps/PersonalProjectOptions.swift','struct','ExistingLibraryEdit'),
    ('ios-app/Apps/SigningSoundStore.swift','struct','SigningSoundReplacement'),
    ('ios-app/Apps/InjectionMethod.swift','struct','OriginalPluginReplacement'),
    ('ios-app/Apps/BundleFileModel.swift','enum','StagedBundleOp'),
    ('ios-app/Apps/BundleFileModel.swift','struct','BundleOverlay')]:
    models += declaration(path,kind,name)+'\n'
models += 'struct PersonalLibraryApp { var id = UUID(); var name: String; var bundleID: String; var version: String }\n'
models += 'enum ArabicTranslatePrefs { static func isOn(_ id: String) -> Bool { true } }\n'
models += 'func personalText(_ en: String,_ ar: String) -> String { ar }\n'
models += r'''
protocol ObservableObject {}
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
@MainActor final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership(); var active = 0
    func beginMutation() throws -> UUID { active += 1; return UUID() }
    func endMutation(_ token: UUID) { active -= 1 }
}
@MainActor final class PersonalSigningOperation { static let shared = PersonalSigningOperation(); var running = false }
enum MirsaManagedTmp {
    static func begin(_ kind: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recipe-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false); return url
    }
    static func end(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}
final class DiscoveryDownloader {
    func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let dest = try MirsaManagedTmp.begin("ipa").appendingPathComponent("Download.ipa")
        try Data("inert fixture".utf8).write(to: dest); return dest
    }
}
enum SigningRecipeDownload {
    static func addon(_ url: URL, destination: URL) async throws { try Data("inert fixture".utf8).write(to: destination) }
}
@MainActor final class IPATweakLibrary {
    struct Tweak { let id = UUID() }
    static let shared = IPATweakLibrary()
    func addFile(_ url: URL) async throws -> Tweak { Tweak() }
}
@MainActor final class PersonalAppsLibrary {
    static let shared = PersonalAppsLibrary()
    let root = try! MirsaManagedTmp.begin("library")
    var items: [UUID: PersonalLibraryApp] = [:]; var failDraft = false
    func add(_ url: URL, signed: Bool, onAdded: ((PersonalLibraryApp) -> Void)? = nil) async throws {
        precondition(!signed)
        let app = PersonalLibraryApp(name:"Source", bundleID:"org.example.source", version:"1")
        items[app.id] = app; onAdded?(app)
    }
    func draftURL(_ app: PersonalLibraryApp) -> URL {
        (failDraft ? root.appendingPathComponent("missing-directory") : root).appendingPathComponent(app.id.uuidString + ".json")
    }
    func delete(_ app: PersonalLibraryApp) throws { items.removeValue(forKey:app.id) }
}
'''
project=(root/'ios-app/Apps/SigningRecipeProject.swift').read_text().replace('import SwiftUI','')
with tempfile.TemporaryDirectory() as d:
    d=Path(d)
    (d/'models.swift').write_text(models)
    (d/'project.swift').write_text(project)
    (d/'test.swift').write_text(fixtures)
    subprocess.run([swiftc,'-swift-version','5','-parse-as-library',str(root/'ios-app/Apps/SigningRecipe.swift'),str(root/'ios-app/Apps/SigningTools43Entitlements.swift'),str(d/'models.swift'),str(d/'project.swift'),str(d/'test.swift'),'-o',str(d/'test')],check=True)
    subprocess.run([str(d/'test')],check=True)
    # Typecheck the production C-FFI path against the canonical native header, not a handwritten API.
    ffi=d/'AirliftFFI'; ffi.mkdir()
    (ffi/'airlift.h').write_text((root/'rust-core/include/airlift.h').read_text())
    (ffi/'module.modulemap').write_text('module AirliftFFI { header "airlift.h" export * }')
    (d/'download-errors.swift').write_text('enum DiscoveryDownloader { enum Failure: Error { case network(String), unsafe(String) } }')
    subprocess.run([swiftc,'-swift-version','5','-typecheck','-I',str(ffi),str(root/'ios-app/Apps/SigningRecipe.swift'),str(root/'ios-app/Apps/SigningRecipeDownload.swift'),str(d/'download-errors.swift')],check=True)
    print('PASS production add-on download FFI typecheck against canonical Rust C header')

for path in ['ios-app/Apps/SigningRecipeView.swift','ios-app/Apps/SigningRecipeProject.swift','ios-app/Apps/SigningRecipeDownload.swift','ios-app/Apps/PersonalProjectDetailView.swift','ios-app/Apps/PersonalProjectOptions.swift','ios-app/MirsaApp.swift']:
    subprocess.run([swiftc,'-frontend','-parse',str(root/path)],check=True)
view=(root/'ios-app/Apps/SigningRecipeView.swift').read_text()
assert 'SigningRecipePreview(recipe: recipe)' in view and 'restorer.restore(recipe)' in view
assert 'read(upToCount: SigningRecipe.maximumBytes + 1)' in view
assert 'SigningRecipeLauncher(app: app, draft: $draft, disabled: busy)' in (root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
restorer=(root/'ios-app/Apps/SigningRecipeProject.swift').read_text()
assert 'DiscoveryDownloader().download(source' in restorer
assert 'IPATweakLibrary.shared.addFile(named)' in restorer
assert 'library.add(ipa, signed: false)' in restorer
assert 'try JSONEncoder().encode(draft)' in restorer
assert 'signing.start(' not in restorer and 'install(' not in restorer
assert 'al_discovery_download' in (root/'ios-app/Apps/SigningRecipeDownload.swift').read_text()
assert 'URLSession' not in (root/'ios-app/Apps/SigningRecipeDownload.swift').read_text().replace('No URLSession fallback','')
print('PASS review-before-network UI, bounded importer, real unsigned project restoration, native pinned download/add-on validation wiring; Swift UI syntax parsed')
