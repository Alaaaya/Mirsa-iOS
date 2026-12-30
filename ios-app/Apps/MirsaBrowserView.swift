import Combine
import SwiftUI
import WebKit

/// Safari-style in-app browser. Entry contract for the integrator:
///   .fullScreenCover(isPresented: $show) { MirsaBrowserView(initialURL: nil) { show = false } }
/// IPA responses are cancelled in the web view and routed to MirsaBrowserRouter (pinned transport).
/// Multi-tab browser: each tab owns its own web view; "+" opens a fresh empty tab
/// (start page), the tab count opens the tab grid, target=_blank opens a new tab.
/// "Done" closes the browser. History is in-session only, never persisted.
/// Patch #65 — one browser tab: its own web view and its own navigation
/// state. The model owns the tabs; the view reads the selected tab through it.
@MainActor
/// Patch #77 (build fix): MirsaBrowserTab is Identifiable now (it already
/// has `let id = UUID()`), so `ForEach(model.tabs)` in tabsSheet compiles.
final class MirsaBrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    @Published var address = ""
    @Published var title = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var loading = false
    @Published var progress: Double = 0
    private var observers: [NSKeyValueObservation] = []
    weak var owner: MirsaBrowserModel?

    init(owner: MirsaBrowserModel?) {
        self.owner = owner
        let config = WKWebViewConfiguration()
        // Isolated, non-persistent store: nothing from this browser is shared with other contexts.
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observers = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading, options: [.new]) { [weak self] w, _ in Task { @MainActor in self?.loading = w.isLoading } },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in Task { @MainActor in self?.title = w.title ?? "" } },
            webView.observe(\.url, options: [.new]) { [weak self] w, _ in Task { @MainActor in
                if let u = w.url, u.scheme != "about" { self?.address = u.absoluteString }
                else if w.url?.scheme == "about" { self?.address = "" }
            } }
        ]
    }

    func go(_ text: String) {
        guard let url = MirsaBrowserPolicy.address(from: text) else {
            owner?.notice = tr("Enter a web address.", "اكتب عنوان موقع.")
            return
        }
        owner?.notice = nil
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        title = webView.title ?? title
        guard let url = webView.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let pageTitle = (webView.title?.isEmpty == false) ? webView.title! : (url.host ?? url.absoluteString)
        owner?.recordHistory(title: pageTitle, url: url.absoluteString)
    }

    // MARK: navigation policy
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        switch MirsaBrowserPolicy.decide(navigation: url) {
        case .allow: decisionHandler(.allow)
        case .refuse(let why): owner?.notice = why; decisionHandler(.cancel)
        case .download(let u): owner?.router.route(u); decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse,
              let url = http.url else { decisionHandler(.allow); return }
        let verdict = MirsaBrowserPolicy.decide(response: url, mimeType: http.mimeType,
            contentDisposition: http.value(forHTTPHeaderField: "Content-Disposition"), canShow: navigationResponse.canShowMIMEType)
        switch verdict {
        case .allow: decisionHandler(.allow)
        case .refuse(let why): owner?.notice = why; decisionHandler(.cancel)
        case .download(let u):
            // Always cancel: never hand the response to WKDownload (it would carry web cookies).
            let size = http.expectedContentLength > 0 ? http.expectedContentLength : nil
            owner?.router.route(u, expectedBytes: size)
            decisionHandler(.cancel)
        }
    }

    /// target=_blank (and window.open): a real new tab, never a navigation
    /// of the current one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           MirsaBrowserPolicy.decide(navigation: url) == .allow {
            owner?.newTab(url: url)
        }
        return nil
    }
}

/// Patch #65 — multi-tab browser model. The tabs own their web views; this
/// model owns the tab list, the selection, the shared history and the
/// download router. The view reads the selected tab's state through the
/// computed properties below, and the model forwards the selected tab's
/// changes so the view re-renders when the page navigates.
@MainActor
final class MirsaBrowserModel: NSObject, ObservableObject {
    /// One entry of the in-session history (never persisted).
    struct HistoryEntry: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let url: String
        let date: Date
    }

    @Published var tabs: [MirsaBrowserTab] = []
    @Published var selectedTabID = UUID()
    @Published var notice: String?
    @Published private(set) var history: [HistoryEntry] = []
    let router: MirsaBrowserRouter
    private var tabForwarding: AnyCancellable?

    /// The selected tab (the list always has at least one).
    var selectedTab: MirsaBrowserTab { tabs.first { $0.id == selectedTabID } ?? tabs[0] }
    // State of the selected tab, for the view (forwarded via objectWillChange).
    var webView: WKWebView { selectedTab.webView }
    var address: String { selectedTab.address }
    var title: String { selectedTab.title }
    var canGoBack: Bool { selectedTab.canGoBack }
    var canGoForward: Bool { selectedTab.canGoForward }
    var loading: Bool { selectedTab.loading }
    var progress: Double { selectedTab.progress }

    init(router: MirsaBrowserRouter? = nil) {
        self.router = router ?? MirsaBrowserRouter()
        super.init()
        let first = MirsaBrowserTab(owner: self)
        tabs = [first]
        selectedTabID = first.id
        forwardSelectedTab()
    }

    /// The view observes this model, not the tabs: forward the selected
    /// tab's changes so the address bar, title and progress stay live.
    private func forwardSelectedTab() {
        tabForwarding = selectedTab.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func selectTab(_ tab: MirsaBrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        selectedTabID = tab.id
        forwardSelectedTab()
        objectWillChange.send()
    }

    /// Appends a tab at the end and makes it active. Loads the URL when given
    /// (target=_blank); otherwise it stays empty (about:blank) with the start page.
    func newTab(url: URL? = nil) {
        let tab = MirsaBrowserTab(owner: self)
        tabs.append(tab)
        selectedTabID = tab.id
        forwardSelectedTab()
        if let url { tab.webView.load(URLRequest(url: url)) }
        objectWillChange.send()
    }

    /// Closes a tab. Closing the selected one selects a neighbour first.
    /// The last tab is never removed — it is blanked instead, so the
    /// browser always has exactly one tab to show.
    func closeTab(_ tab: MirsaBrowserTab) {
        guard let idx = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if tabs.count == 1 {
            tab.webView.load(URLRequest(url: URL(string: "about:blank")!))
            return
        }
        if tab.id == selectedTabID {
            selectedTabID = (idx > 0 ? tabs[idx - 1] : tabs[1]).id
        }
        tabs.remove(at: idx)
        forwardSelectedTab()
        objectWillChange.send()
    }

    func go(_ text: String) { selectedTab.go(text) }

    func clearHistory() { history.removeAll() }

    func recordHistory(title: String, url: String) {
        let entry = HistoryEntry(title: title, url: url, date: Date())
        if history.first?.url != entry.url {
            history.insert(entry, at: 0)
            if history.count > 50 { history.removeLast(history.count - 50) }
        }
    }
}

/// Patch #65 — the web view lives in a container so switching tabs swaps
/// the visible web view; a bare UIViewRepresentable cannot replace its UIView.
/// A tab keeps its page (and back/forward list) while it is off-screen.
private struct BrowserWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        pin(webView, in: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard uiView.subviews.first !== webView else { return }
        uiView.subviews.forEach { $0.removeFromSuperview() }
        pin(webView, in: uiView)
    }

    private func pin(_ webView: WKWebView, in container: UIView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}

struct MirsaBrowserView: View {
    @StateObject private var model = MirsaBrowserModel()
    @State private var field = ""
    @FocusState private var focused: Bool
    let initialURL: URL?
    let onClose: () -> Void

    init(initialURL: URL? = nil, onClose: @escaping () -> Void) {
        self.initialURL = initialURL
        self.onClose = onClose
    }

    var body: some View {
        BrowserBody(model: model, field: $field, focused: $focused, initialURL: initialURL, onClose: onClose)
    }
}

private struct BrowserBody: View {
    @ObservedObject var model: MirsaBrowserModel
    @ObservedObject var router: MirsaBrowserRouter
    @Binding var field: String
    var focused: FocusState<Bool>.Binding
    let initialURL: URL?
    let onClose: () -> Void
    @State private var chromeHidden = false
    @State private var showHistory = false
    @State private var showTabs = false

    // Safari-style chrome tones (the browser chrome is always dark).
    private let chromeBG = Color(white: 0.17)
    private let pillBG = Color(white: 0.10)

    init(model: MirsaBrowserModel, field: Binding<String>, focused: FocusState<Bool>.Binding, initialURL: URL?, onClose: @escaping () -> Void) {
        _model = ObservedObject(wrappedValue: model); _router = ObservedObject(wrappedValue: model.router); _field = field; self.focused = focused
        self.initialURL = initialURL; self.onClose = onClose
    }

    /// Host shown in the address bar when not editing; "" when the text is not a URL.
    private static func displayHost(of text: String) -> String {
        guard let url = MirsaBrowserPolicy.address(from: text) else { return "" }
        return url.host ?? ""
    }

    private var host: String { Self.displayHost(of: model.address) }
    private var isHTTPS: Bool { URL(string: model.address)?.scheme?.lowercased() == "https" }
    private var shareURL: URL? {
        guard !model.address.isEmpty, let u = URL(string: model.address),
              u.scheme == "http" || u.scheme == "https" else { return nil }
        return u
    }
    private var pageTitle: String {
        if !model.title.isEmpty { return model.title }
        if !host.isEmpty { return host }
        return tr("Browser", "المتصفح")
    }
    /// Title of one tab (used by the tab strip and the tab grid).
    private static func tabTitle(for tab: MirsaBrowserTab) -> String {
        if !tab.title.isEmpty { return tab.title }
        let host = displayHost(of: tab.address)
        if !host.isEmpty { return host }
        return tr("New Tab", "تبويب جديد")
    }
    private var tabTitle: String { Self.tabTitle(for: model.selectedTab) }

    var body: some View {
        VStack(spacing: 0) {
            if !chromeHidden {
                topBar
                tabRow
                addressBar
                if model.loading { ProgressView(value: model.progress).progressViewStyle(.linear).tint(.white) }
                if let n = model.notice {
                    Text(n).font(.footnote).foregroundColor(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                        .background(chromeBG)
                        .onTapGesture { model.notice = nil }
                }
            }
            ZStack(alignment: .topTrailing) {
                BrowserWebView(webView: model.webView)
                // Patch #65: an empty tab shows the start page (suggested
                // sites) over the blank web view; it goes away once the tab
                // navigates somewhere.
                if model.address.isEmpty {
                    startPage
                }
                if chromeHidden {
                    Button { withAnimation { chromeHidden = false } } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .accessibilityLabel(tr("Show toolbars", "إظهار الأشرطة"))
                }
            }
            if !router.items.isEmpty && !chromeHidden { downloads }
            if !chromeHidden { bottomBar }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { if let u = initialURL { model.webView.load(URLRequest(url: u)) } }
        .onChange(of: model.address) { new in if !focused.wrappedValue { field = Self.displayHost(of: new) } }
        .onChange(of: focused.wrappedValue) { isFocused in
            if isFocused { field = model.address }
            else if field == model.address { field = host }
        }
        .sheet(isPresented: $showHistory) { historySheet }
        .sheet(isPresented: $showTabs) { tabsSheet }
    }

    private func icon(_ name: String, label: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 16, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(MirsaPalette.textPrimary.opacity(0.10), in: Circle())
                .foregroundColor(MirsaPalette.textPrimary.opacity(enabled ? 1 : 0.3))
        }.disabled(!enabled).accessibilityLabel(label)
    }

    private func bottomIcon(_ name: String, label: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 21))
                .foregroundColor(enabled ? .blue : Color.white.opacity(0.3))
                .frame(width: 32, height: 32)
        }.disabled(!enabled).accessibilityLabel(label)
    }

    // MARK: Safari-style chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            icon("clock.arrow.circlepath", label: tr("History", "السجل")) { showHistory = true }
            Text(pageTitle)
                .font(.headline)
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
            Button { onClose() } label: {
                Text(tr("Done", "تم"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Color.white.opacity(0.22), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Done", "تم"))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(chromeBG)
    }

    private var tabRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundColor(.white)
                Button { focused.wrappedValue = true } label: {
                    Text(tabTitle)
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Edit address", "تعديل العنوان"))
                // Patch #65: X closes this tab (a neighbour becomes active;
                // the last tab is blanked, never removed).
                Button { model.closeTab(model.selectedTab) } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Close tab", "إغلاق التبويب"))
            }
            .padding(.horizontal, 8).frame(height: 38)
            .background(pillBG, in: RoundedRectangle(cornerRadius: 12))
            // Patch #65: "+" now really opens a new empty tab (start page)
            // and makes it active; it used to just blank the current tab.
            icon("plus", label: tr("New tab", "تبويب جديد")) { model.newTab(); focused.wrappedValue = true }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
        .background(chromeBG)
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Image(systemName: isHTTPS ? "lock.fill" : "globe")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 24)
            TextField(tr("Search or enter address", "اكتب عنوان"), text: $field)
                .focused(focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit {
                    let typed = field
                    focused.wrappedValue = false
                    model.go(typed)
                    let h = Self.displayHost(of: typed)
                    if !h.isEmpty { field = h }
                }
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
            Button {
                if model.loading { model.webView.stopLoading() } else { model.webView.reload() }
            } label: {
                Image(systemName: model.loading ? "xmark.circle" : "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Reload", "تحديث"))
        }
        .padding(.horizontal, 10).frame(height: 42)
        .background(pillBG, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .background(chromeBG)
    }

    private var bottomBar: some View {
        HStack {
            bottomIcon("chevron.left", label: tr("Back", "رجوع"), enabled: model.canGoBack) { model.webView.goBack() }
            Spacer()
            bottomIcon("chevron.right", label: tr("Forward", "قدام"), enabled: model.canGoForward) { model.webView.goForward() }
            Spacer()
            if let u = shareURL {
                ShareLink(item: u) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 21))
                        .foregroundColor(.blue)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel(tr("Share", "مشاركة"))
            } else {
                Image(systemName: "square.and.arrow.up").font(.system(size: 21))
                    .foregroundColor(Color.white.opacity(0.3))
                    .frame(width: 32, height: 32)
                    .accessibilityLabel(tr("Share", "مشاركة"))
            }
            Spacer()
            Button { showTabs = true } label: {
                // Patch #65: the real tab count, not a hardcoded 1.
                Text("\(model.tabs.count)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.blue)
                    .frame(width: 26, height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.blue, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Tabs", "التبويبات"))
            Spacer()
            bottomIcon("arrow.up.left.and.arrow.down.right", label: tr("Full screen", "ملء الشاشة")) {
                withAnimation { chromeHidden = true }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(chromeBG)
    }

    // MARK: sheets

    private var historySheet: some View {
        NavigationStack {
            Group {
                if model.history.isEmpty {
                    Text(tr("No pages visited yet.", "ما زرت أي صفحة بعد."))
                        .foregroundStyle(MirsaPalette.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(model.history) { entry in
                            Button {
                                showHistory = false
                                model.go(entry.url)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).lineLimit(2).mirsaNaturalDirection(entry.title)
                                    Text(MirsaBidi.isolateLTR(entry.url)).font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                                        .mirsaLTRIdentifier()
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(tr("History", "السجل"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Done", "تم")) { showHistory = false }
                }
                if !model.history.isEmpty {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(tr("Clear", "مسح")) { model.clearHistory() }
                    }
                }
            }
        }
    }

    /// Patch #65 — the real tab grid: every tab is a row (tap to open it,
    /// the active one gets a checkmark), swipe to close, and "New tab"
    /// appends a tab at the end, opens it and closes the sheet. The old
    /// version showed one card and its "New tab" blanked the current tab.
    private var tabsSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    ForEach(model.tabs) { tab in
                        Button {
                            model.selectTab(tab)
                            showTabs = false
                            focused.wrappedValue = tab.address.isEmpty
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "globe")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundColor(.white)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Self.tabTitle(for: tab)).lineLimit(2).mirsaNaturalDirection(Self.tabTitle(for: tab))
                                    Text(tab.address.isEmpty ? tr("Empty tab", "تبويب فاضي") : MirsaBidi.isolateLTR(tab.address))
                                        .font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                                        .mirsaLTRIdentifier()
                                }
                                Spacer()
                                if tab.id == model.selectedTabID {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { indexSet in
                        for idx in indexSet { model.closeTab(model.tabs[idx]) }
                    }
                }
                .listStyle(.plain)
                Button {
                    model.newTab()
                    showTabs = false
                    focused.wrappedValue = true
                } label: {
                    Label(tr("New tab", "تبويب جديد"), systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
            .navigationTitle(tr("Tabs", "التبويبات"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Done", "تم")) { showTabs = false }
                }
            }
        }
    }

    // MARK: start page

    /// Patch #65 — start page for an empty tab: suggested sites. The
    /// link/search field is the address bar above (focused when the tab
    /// opens); tapping a site navigates and dismisses the keyboard.
    private struct SuggestedSite: Identifiable {
        let id = UUID()
        let name: String
        let url: String
        let color: Color
    }

    private static let suggestedSites: [SuggestedSite] = [
        .init(name: "Google", url: "https://www.google.com", color: Color(red: 0.26, green: 0.52, blue: 0.96)),
        .init(name: "DuckDuckGo", url: "https://duckduckgo.com", color: Color(red: 0.85, green: 0.25, blue: 0.20)),
        .init(name: "Bing", url: "https://www.bing.com", color: Color(red: 0.0, green: 0.48, blue: 0.83)),
        .init(name: "fast.com", url: "https://fast.com", color: Color(red: 0.85, green: 0.10, blue: 0.20)),
        .init(name: "GitHub", url: "https://github.com", color: Color(red: 0.15, green: 0.15, blue: 0.18)),
        .init(name: "Wikipedia", url: "https://www.wikipedia.org", color: Color(red: 0.20, green: 0.20, blue: 0.20)),
    ]

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(tr("Suggested sites", "مواقع مقترحة"))
                    .font(.headline)
                    .foregroundColor(.white)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
                    ForEach(Self.suggestedSites) { site in
                        Button {
                            focused.wrappedValue = false
                            model.go(site.url)
                        } label: {
                            VStack(spacing: 8) {
                                Text(String(site.name.prefix(1)))
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 48, height: 48)
                                    .background(site.color, in: Circle())
                                Text(site.name)
                                    .font(.subheadline)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .background(Color.black)
    }

    private var downloads: some View {
        VStack(spacing: 6) {
            ForEach(router.items.prefix(3)) { it in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(it.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        switch it.state {
                        case .downloading(let p):
                            MirsaLiquidProgress(value: p)
                        case .validating: Text(tr("Checking IPA…", "عم يفحص IPA…")).font(.caption).opacity(0.7)
                        case .added: Text(tr("Added to Downloads", "انضاف للتنزيلات")).font(.caption).opacity(0.7)
                        case .failed(let m): Text(m).font(.caption).foregroundColor(.orange)
                        }
                    }
                    Spacer(minLength: 0)
                    switch it.state {
                    case .downloading: icon("xmark", label: tr("Cancel", "إلغاء")) { router.cancel(it.id) }
                    case .added(let bid, let ver):
                        icon("arrow.down.app", label: tr("Install", "تثبيت")) {
                            let item = DownloadsLibrary.shared.items.first { $0.bundleID == bid && $0.version == ver }
                            if let item { NotificationCenter.default.post(name: .mirsaIncomingIPA, object: DownloadsLibrary.ipaURL(item)) }
                            router.dismiss(it.id)
                        }
                    case .failed: icon("xmark", label: tr("Dismiss", "إخفاء")) { router.dismiss(it.id) }
                    case .validating: EmptyView()
                    }
                }
                .padding(10).foregroundColor(MirsaPalette.textPrimary)
                .background(MirsaPalette.textPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}


extension Notification.Name {
    /// Posted with an IPA file URL; ContentView routes it through the single confirmation sheet.
    static let mirsaIncomingIPA = Notification.Name("mirsa.incomingIPA")
}
