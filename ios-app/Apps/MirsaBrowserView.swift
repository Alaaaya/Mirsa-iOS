import SwiftUI
import WebKit

/// Safari-style in-app browser. Entry contract for the integrator:
///   .fullScreenCover(isPresented: $show) { MirsaBrowserView(initialURL: nil) { show = false } }
/// IPA responses are cancelled in the web view and routed to MirsaBrowserRouter (pinned transport).
/// Single-tab browser: the tab strip shows the one current tab; "+" and the tab's X open a fresh
/// empty tab, "Done" closes the browser. History is in-session only, never persisted.
@MainActor
final class MirsaBrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    /// One entry of the in-session history (never persisted).
    struct HistoryEntry: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let url: String
        let date: Date
    }

    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var loading = false
    @Published var progress: Double = 0
    @Published var address = ""
    @Published var title = ""
    @Published var notice: String?
    @Published private(set) var history: [HistoryEntry] = []
    let router: MirsaBrowserRouter
    let webView: WKWebView
    private var observers: [NSKeyValueObservation] = []

    init(router: MirsaBrowserRouter? = nil) {
        self.router = router ?? MirsaBrowserRouter()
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
        guard let url = MirsaBrowserPolicy.address(from: text) else { notice = tr("Enter a web address.", "اكتب عنوان موقع."); return }
        notice = nil
        webView.load(URLRequest(url: url))
    }

    /// Fresh empty tab: back to about:blank. The address clears via the url observer.
    func newTab() {
        notice = nil
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    func clearHistory() { history.removeAll() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        title = webView.title ?? title
        guard let url = webView.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let pageTitle = (webView.title?.isEmpty == false) ? webView.title! : (url.host ?? url.absoluteString)
        let entry = HistoryEntry(title: pageTitle, url: url.absoluteString, date: Date())
        if history.first?.url != entry.url {
            history.insert(entry, at: 0)
            if history.count > 50 { history.removeLast(history.count - 50) }
        }
    }

    // MARK: navigation policy
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        switch MirsaBrowserPolicy.decide(navigation: url) {
        case .allow: decisionHandler(.allow)
        case .refuse(let why): notice = why; decisionHandler(.cancel)
        case .download(let u): router.route(u); decisionHandler(.cancel)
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
        case .refuse(let why): notice = why; decisionHandler(.cancel)
        case .download(let u):
            // Always cancel: never hand the response to WKDownload (it would carry web cookies).
            let size = http.expectedContentLength > 0 ? http.expectedContentLength : nil
            router.route(u, expectedBytes: size)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           MirsaBrowserPolicy.decide(navigation: url) == .allow { webView.load(navigationAction.request) }
        return nil
    }
}

private struct BrowserWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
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
    private var tabTitle: String {
        if !model.title.isEmpty { return model.title }
        if !host.isEmpty { return host }
        return tr("New Tab", "تبويب جديد")
    }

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
                .background(Color.white.opacity(0.10), in: Circle())
                .foregroundColor(.white.opacity(enabled ? 1 : 0.3))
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
                Button { model.newTab() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Close tab", "إغلاق التبويب"))
            }
            .padding(.horizontal, 8).frame(height: 38)
            .background(pillBG, in: RoundedRectangle(cornerRadius: 12))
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
                Text("1")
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
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(model.history) { entry in
                            Button {
                                showHistory = false
                                model.go(entry.url)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).lineLimit(1)
                                    Text(entry.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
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

    private var tabsSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundColor(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tabTitle).lineLimit(1)
                        Text(model.address.isEmpty ? tr("Empty tab", "تبويب فاضي") : model.address)
                            .font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { showTabs = false; model.newTab() } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Close tab", "إغلاق التبويب"))
                }
                .padding(12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                Button {
                    showTabs = false
                    model.newTab()
                    focused.wrappedValue = true
                } label: {
                    Label(tr("New tab", "تبويب جديد"), systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding()
            .navigationTitle(tr("Tabs", "التبويبات"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Done", "تم")) { showTabs = false }
                }
            }
        }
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
                .padding(10).foregroundColor(.white)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}


extension Notification.Name {
    /// Posted with an IPA file URL; ContentView routes it through the single confirmation sheet.
    static let mirsaIncomingIPA = Notification.Name("mirsa.incomingIPA")
}
