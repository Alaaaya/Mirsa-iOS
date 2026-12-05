#!/usr/bin/env python3
"""Source regressions for account sharing. Runtime/Xcode validation runs separately."""
from pathlib import Path
r=Path(__file__).resolve().parents[2]
v=(r/'ios-app/Apps/AppStoreAccountView.swift').read_text()
m=(r/'ios-app/Apps/AppStoreSection.swift').read_text()
c=(r/'ios-app/AppStore/StoreOnDeviceClient.swift').read_text()
assert '@State private var account:' not in v
assert '@ObservedObject private var session = AppStoreSectionModel.shared' in v
assert 'session.updateAccount(newValue)' in v
assert 'await session.refresh()' in v
assert 'revision == sessionRevision' in m
assert 'let current = try?' not in m
assert 'country ?? account.country' in c
assert 'accountAvailable.contains(app.id)' in v
# Download button: the inline-cancel change keeps the row's OWN button live while its
# transfer runs (it becomes Cancel). Every other row stays disabled while busy, and
# canDownload == false always disables. A second start is impossible: both entry points
# guard busy == nil.
assert '.disabled((busy != nil && inlineTransferAppID != app.id) || !canDownload(app))' in v
assert 'if inlineTransferAppID == app.id && busy != nil && !inlineIsGet { cancelInlineTransfer() }' in v
gs=v[v.index('    private func guardedStart('):v.index('    private func acquire(')]
assert gs.split('\n')[1].strip()=='guard busy == nil else { return }'
rn=v[v.index('    private func run('):v.index('    private func signIn(')]
assert rn.split('\n')[1].strip()=='guard busy == nil else { return }'
assert 'guard canDownload(app) else { selected = app; return }' in v
ci=v[v.index('    private func cancelInlineTransfer('):]
assert 'guard transfer?.phase == .downloading else { return }' in ci.split('\n    }')[0]
assert 'availableInStore(found, country: accountCountry)' in v
assert 'local.downloadOwnedApp(app, externalVersionID: externalVersionID)' in c
# Commerce, authentication and downloads must remain byte-identical.
import subprocess,re
for name in ['signIn', 'verify', 'signOut', 'downloadOwnedApp', 'acquireFreeApp', 'availableVersions']:
 old=subprocess.check_output(['git','show','HEAD:ios-app/AppStore/StoreOnDeviceClient.swift'],cwd=r,text=True)
 def method(s):
  start=s.index('    func '+name+'(')
  end=s.find('\n    func ',start+1)
  return s[start:end if end!=-1 else s.rfind('\n}')]
 assert method(old)==method(c), name
print('PASS shared session, refresh race/error guards, search-only storefront, fail-closed account availability and untouched auth/download methods')
h=(r/'ios-app/AppStore/StorePurchaseHistory.swift').read_text()
assert 'MZPurchaseDaap.woa/purchase' in h
assert 'cookies.buildCookieHeader(url)' in h
assert 'HistorySessionCookies.historyCookies(owner.cookie)' in h
assert 'completionHandler(nil)' in h
assert 'X-Apple-ActionSignature' in h
assert 'adsr' in h and 'asdp' in h
assert 'EncryptedIPAEntry' not in m[m.index('struct AppStorePurchasesPage'):]
print('PASS history uses signed Apple DAAP, blocks credential redirects, replaces local-file fake purchases')

# Search presentation hides account-only content without replacing the session/login flow.
tabs=(r/'ios-app/Apps/EncryptedAppsTab.swift').read_text()
search=tabs[tabs.index('    @ViewBuilder private var searchPage:'):tabs.index('    private var filteredEntries:')]
_sh=tabs.index('.sheet(isPresented: $showingAppStore')
sheet=tabs[_sh:tabs.index('\n        .', _sh+1)]  # the sheet modifier only (scrim modifier was removed)
assert 'AppStoreAccountView(onDownloaded:' in sheet
assert 'searchOnly: true' in search and 'searchOnly: true' not in sheet
assert 'if !searchOnly {\n                        StoreGalleryHeader(title: t("My App Store"' in v
signed=v[v.index('    @ViewBuilder private func signedInCards('):v.index('    // MARK: result row')]
assert signed.index('if !searchOnly {') < signed.index('confirmSignOut = true') < signed.index('searchControls(a)')
assert 'searchControls(a)' in signed
assert 'else if searchOnly {' in v and 'else if needsCode { verificationCard } else { signInCard }' in v
assert 'private var infoCard:' in v and 'private var signInCard:' in v
assert 'store-account-profile' in m and 'store-sign-out' in m
print('PASS Search hides header, explainer, profile/logout and login form; Account and its login sheet retain account controls and shared session')
