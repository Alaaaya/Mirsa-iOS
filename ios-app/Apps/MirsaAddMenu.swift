import SwiftUI

/// Patch #64 — one shared add (import) menu for the Apps page ("تطبيقاتك")
/// and the Projects page, so the two can never drift apart again.
/// Always the same order, always the same icons: Files, link, Browser.
/// A caller can append its own extra items after them (the Apps page
/// appends Hidden apps); the import trio itself never changes.
/// Labels use tr() — the keys already exist in all five languages
/// (deByEnglish + ckb/kmr maps), so both call sites keep their text.
struct MirsaAddMenu<Extra: View>: View {
    let onFiles: () -> Void
    let onLink: () -> Void
    let onBrowser: () -> Void
    @ViewBuilder let extra: () -> Extra

    init(
        onFiles: @escaping () -> Void,
        onLink: @escaping () -> Void,
        onBrowser: @escaping () -> Void,
        @ViewBuilder extra: @escaping () -> Extra
    ) {
        self.onFiles = onFiles
        self.onLink = onLink
        self.onBrowser = onBrowser
        self.extra = extra
    }

    var body: some View {
        Button { onFiles() } label: { Label(tr("From Files", "من الملفات"), systemImage: "folder") }
        Button { onLink() } label: { Label(tr("From link", "من رابط"), systemImage: "link") }
        Button { onBrowser() } label: { Label(tr("Browser", "المتصفح"), systemImage: "safari") }
        extra()
    }
}

extension MirsaAddMenu where Extra == EmptyView {
    init(
        onFiles: @escaping () -> Void,
        onLink: @escaping () -> Void,
        onBrowser: @escaping () -> Void
    ) {
        self.init(onFiles: onFiles, onLink: onLink, onBrowser: onBrowser) { EmptyView() }
    }
}
