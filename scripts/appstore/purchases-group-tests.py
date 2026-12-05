#!/usr/bin/env python3
"""Exercise the actual grid columns and existing filters, with no Apple calls."""
from pathlib import Path
import subprocess, tempfile, sys
r = Path(__file__).resolve().parents[2]
ui = (r/'ios-app/Apps/AppStoreSection.swift').read_text()
# The original freeze against 6a6325f4 (byte parity plus "only these files may change")
# went stale after many reviewed commits (gallery redesign, multi-account, resume).
# Keep the behaviour it protected as explicit invariants instead.
def section(s, start, end):
    a = s.index(start); return s[a:s.index(end, a + 1)]
page = ui[ui.index('struct AppStorePurchasesPage:'):]
visible = section(page, '    private var visible: [MirsaStorePurchase]', '    var body: some View {')
# Filter semantics unchanged: month cutoff, then name / bundle ID / numeric ID match.
assert 'Calendar.current.date(byAdding: .month, value: -months, to: Date()) ?? .distantPast' in visible
assert '(months == 0 || ($0.date ?? .distantPast) >= cutoff) &&' in visible
assert ('(appliedQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(appliedQuery) ||\n'
        '             $0.bundleID.localizedCaseInsensitiveContains(appliedQuery) || String($0.id).contains(appliedQuery))') in visible
# Query is debounced into appliedQuery; clearing applies at once.
assert 'if query.isEmpty { appliedQuery = ""; return }' in page and 'if !Task.isCancelled { appliedQuery = query }' in page
for trigger in ['appliedQuery', 'months', 'purchases']:
    assert '.onChange(of: ' + trigger + ') { refreshShownPurchases() }' in page, trigger
assert 'shownGroups = StorePurchaseGroups.make(items)' in visible
# History loading: shared model cache, account/generation fenced, encrypted-at-rest per account.
assert '.onReceive(model.$cachedPurchases)' in page and 'purchases = model.cachedPurchases' in page
assert 'if cachedPurchases != result' in ui
assert 'historyGeneration == generation' in ui and 'self.account == account' in ui
assert 'appendingPathComponent("MirsaPurchaseHistory"' in ui and 'SHA256.hash' in ui
assert '.atomic, .completeFileProtectionUntilFirstUserAuthentication' in ui
# Month list (not a grid), localized headers, month and total counts.
assert 'LazyVGrid' not in page and 'purchaseTile(' not in page
assert 'ForEach(shownGroups)' in page and 'purchaseGroup(group)' in page
group = section(page, '    private func purchaseGroup(', '    private func purchaseRow(')
assert 'ForEach(group.items)' in group and 'purchaseRow(item)' in group
assert 'String(group.items.count)' in group and '.isHeader' in group and 'StorePurchaseGroups.title' in group
assert 'account.email' in page and 'String(shownItems.count)' in page and '1028' not in ui
assert 'purchaseFilter(0, title:' in page
# Download path: imports the unmodified file; recovery only on the failed branch.
dl = section(page, '    @MainActor private func download(', '    @MainActor private func recoverDownload(')
assert 'store.add(entry)' in dl and 'EncryptedAppsStore.adopt(file:' in dl
rec = page.split('    @MainActor private func recoverDownload(', 1)[1]
assert 'StoreFreeLicenseRecovery.retryOnce(consent: true' in rec
upstream_ok = True
for line in (r/'vendor/ApplePackage/Sources/CStoreAMD/Upstream/PROVENANCE.txt').read_text().splitlines():
    if '  ' in line and len(line.split('  ')[0]) == 64:
        import hashlib
        digest, path = line.split('  ', 1)
        assert hashlib.sha256((r/'vendor/ApplePackage/Sources/CStoreAMD/Upstream'/path).read_bytes()).hexdigest() == digest, path
print('PASS filter semantics, debounced query, account-fenced encrypted history cache, month list with localized headers and counts, unmodified import path, pinned MIT headers')
if '--source-only' in sys.argv: sys.exit(0)
# Execute the unmodified production grouping helper and original filters.
history = (r/'ios-app/AppStore/StorePurchaseHistory.swift').read_text()
purchase = history[history.index('struct MirsaStorePurchase:'):history.index('/// Read-only own-account')]
groups = (r/'ios-app/Apps/StorePurchaseGroups.swift').read_text()
source = """import Foundation
struct MirsaStoreApp { let id: Int64; let bundleID: String; let name: String; let version: String; let price: Double?; let artworkURL: String }
""" + purchase + groups + """
@main struct Tests {
 static func main() {
  var cal=Calendar(identifier:.gregorian); cal.timeZone=TimeZone(secondsFromGMT:0)!
  func item(_ id:Int64,_ date:Date?)->MirsaStorePurchase {
   .init(id:id,bundleID:"example",name:"App",version:"1",date:date)
  }
  let nov=cal.date(from:DateComponents(year:2026,month:11,day:13))!
  let oct=cal.date(from:DateComponents(year:2026,month:10,day:4))!
  let cacheURL=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let original=[item(1,oct),item(2,nov),item(3,nil)]
  try! JSONEncoder().encode(original).write(to:cacheURL,options:.atomic)
  let restored=try! JSONDecoder().decode([MirsaStorePurchase].self,from:Data(contentsOf:cacheURL))
  precondition(restored == original)
  try! FileManager.default.removeItem(at:cacheURL)
  let groups=StorePurchaseGroups.make([item(1,oct),item(2,nov),item(3,nil),item(4,nov)],calendar:cal)
  precondition(groups.map { $0.items.map(\.id) } == [[2,4],[1],[3]])
  precondition(groups.last!.month == nil)
  precondition(StorePurchaseGroups.make([],calendar:cal).isEmpty)
  let title=StorePurchaseGroups.title(nov,locale:Locale(identifier:"ar"),calendar:cal)
  precondition(!title.isEmpty)
  print("PASS actual month grouping, newest first, stable row IDs, unknown date group, Arabic header")
 }
}
"""
with tempfile.TemporaryDirectory() as d:
 p=Path(d)/'tests.swift';p.write_text(source)
 subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(p),'-o',d+'/tests'],check=True)
 subprocess.run([d+'/tests'],check=True,timeout=20)
