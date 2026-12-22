import SwiftUI
import WebKit
import Security

// Room address kept encoded so it is not plain-text searchable in the public repo.
private let liwanURL: URL = {
    let encoded = "aHR0cHM6Ly9saXdhbi45Mi01LTktOTYuc3NsaXAuaW8v"
    let data = Data(base64Encoded: encoded)!
    return URL(string: String(data: data, encoding: .utf8)!)!
}()
private let night = Color(red: 0.086, green: 0.137, blue: 0.239) // #16233d
private let gold = Color(red: 0.91, green: 0.72, blue: 0.42)

// MARK: - Keychain

enum Keychain {
    private static let service = "de.alaa.liwan"
    private static let account = "room-credentials"

    static func save(username: String, password: String) {
        let value = username + "\n" + password
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func load() -> (username: String, password: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let parts = value.split(separator: "\n", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - App

@main
struct LiwanApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @State private var credentials: (username: String, password: String)? = Keychain.load()
    @State private var loginError: String?

    var body: some View {
        ZStack {
            night.ignoresSafeArea()
            if let credentials {
                WebView(credentials: credentials) {
                    // Wrong password: drop it and show the login form again.
                    Keychain.clear()
                    loginError = "كلمة السر غلط، جرّب مرة تانية"
                    self.credentials = nil
                }
                .ignoresSafeArea(.container, edges: .bottom)
            } else {
                LoginView(error: loginError) { username, password in
                    Keychain.save(username: username, password: password)
                    loginError = nil
                    credentials = (username, password)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

// MARK: - Login

struct LoginView: View {
    var error: String?
    var onLogin: (String, String) -> Void

    @State private var username = "alaa"
    @State private var password = ""

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 54))
                .foregroundStyle(gold)
            Text("ليوان")
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text("مجلس خاص · فريق واحد")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))

            VStack(spacing: 14) {
                TextField("اسم المستخدم", text: $username)
                    .textContentType(.username)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .padding(14)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(.white)
                SecureField("كلمة السر", text: $password)
                    .textContentType(.password)
                    .padding(14)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(.white)
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red.opacity(0.9))
                }
                Button {
                    onLogin(username.trimmingCharacters(in: .whitespaces), password)
                } label: {
                    Text("ادخل المجلس")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(gold, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(Color(red: 0.13, green: 0.09, blue: 0.03))
                }
                .disabled(username.isEmpty || password.isEmpty)
                .opacity(username.isEmpty || password.isEmpty ? 0.5 : 1)
            }
            .padding(.horizontal, 28)
            Spacer()
            Spacer()
        }
    }
}

// MARK: - Web view

struct WebView: UIViewRepresentable {
    var credentials: (username: String, password: String)
    var onAuthFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(credentials: credentials, onAuthFailure: onAuthFailure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.086, green: 0.137, blue: 0.239, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        let refresh = UIRefreshControl()
        refresh.tintColor = UIColor(red: 0.91, green: 0.72, blue: 0.42, alpha: 1)
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        context.coordinator.webView = webView

        webView.load(URLRequest(url: liwanURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let credentials: (username: String, password: String)
        let onAuthFailure: () -> Void
        weak var webView: WKWebView?

        init(credentials: (username: String, password: String), onAuthFailure: @escaping () -> Void) {
            self.credentials = credentials
            self.onAuthFailure = onAuthFailure
        }

        @objc func refresh(_ sender: UIRefreshControl) {
            webView?.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { sender.endRefreshing() }
        }

        // Basic Auth for the private room.
        func webView(_ webView: WKWebView,
                     didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
                    || challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPDigest else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            if challenge.previousFailureCount > 0 {
                completionHandler(.cancelAuthenticationChallenge, nil)
                DispatchQueue.main.async { self.onAuthFailure() }
                return
            }
            let credential = URLCredential(user: credentials.username,
                                           password: credentials.password,
                                           persistence: .forSession)
            completionHandler(.useCredential, credential)
        }

        // External links open in Safari; the room stays in the app.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               let host = url.host,
               host != liwanURL.host,
               navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                if url.host == liwanURL.host {
                    webView.load(URLRequest(url: url))
                } else {
                    UIApplication.shared.open(url)
                }
            }
            return nil
        }

        // JS alert / confirm (e.g. delete-message confirmation).
        func webView(_ webView: WKWebView,
                     runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            presentAlert(title: nil, message: message, confirm: false) { _ in completionHandler() }
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            presentAlert(title: nil, message: message, confirm: true, completion: completionHandler)
        }

        private func presentAlert(title: String?, message: String, confirm: Bool,
                                  completion: @escaping (Bool) -> Void) {
            guard let root = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first?.keyWindow?.rootViewController else {
                completion(false)
                return
            }
            var presenter = root
            while let presented = presenter.presentedViewController { presenter = presented }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            if confirm {
                alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel) { _ in completion(false) })
                alert.addAction(UIAlertAction(title: "تمام", style: .destructive) { _ in completion(true) })
            } else {
                alert.addAction(UIAlertAction(title: "تمام", style: .default) { _ in completion(true) })
            }
            presenter.present(alert, animated: true)
        }
    }
}
