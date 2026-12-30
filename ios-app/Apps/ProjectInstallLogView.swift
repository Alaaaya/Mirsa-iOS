import SwiftUI
import UIKit

/// Flat palette shared by the project page and the install log. Plain colours only, no blur.
/// Dark themes keep the original near-black surfaces; light themes take their
/// surfaces, ink and status colours from MirsaPalette so these screens follow
/// the active theme instead of forcing a dark appearance.
enum LCPalette {
    private static var light: Bool { MirsaPalette.scheme == .light }
    static var bg: Color { light ? MirsaPalette.sheet : Color(red: 0.039, green: 0.039, blue: 0.047) }
    static var card: Color { light ? MirsaPalette.cardRaised : Color(red: 0.094, green: 0.094, blue: 0.102) }
    static var cardStroke: Color { light ? MirsaPalette.stroke : Color(red: 0.141, green: 0.141, blue: 0.157) }
    static var field: Color { light ? MirsaPalette.sheet : Color(red: 0.11, green: 0.11, blue: 0.12) }
    static var pill: Color { light ? MirsaPalette.card : Color(red: 0.173, green: 0.173, blue: 0.18) }
    static var green: Color { light ? MirsaPalette.success : Color(red: 0.204, green: 0.78, blue: 0.349) }
    static var signGreen: Color { light ? MirsaPalette.success : Color(red: 0.157, green: 0.655, blue: 0.271) }
    static var cyan: Color { light ? MirsaPalette.accentSoft : Color(red: 0.353, green: 0.784, blue: 0.98) }
    static var red: Color { light ? MirsaPalette.danger : Color(red: 1, green: 0.271, blue: 0.227) }
    static var versionBG: Color { light ? MirsaPalette.accent.opacity(0.14) : Color(red: 0.106, green: 0.176, blue: 0.243) }
    static var versionText: Color { light ? MirsaPalette.accent : Color(red: 0.247, green: 0.663, blue: 0.961) }
    static var updateBG: Color { light ? MirsaPalette.success.opacity(0.14) : Color(red: 0.11, green: 0.165, blue: 0.133) }
    static var mint: Color { light ? MirsaPalette.success : Color(red: 0.306, green: 0.871, blue: 0.639) }
    static var logBG: Color { light ? MirsaPalette.sheet : Color.black }
    /// Soft mint well behind the install log header icon.
    static var mintWell: Color { light ? MirsaPalette.success.opacity(0.14) : Color(red: 0.086, green: 0.157, blue: 0.137) }
    /// Soft mint capsule behind the header's close button.
    static var mintChip: Color { light ? MirsaPalette.success.opacity(0.16) : Color(red: 0.078, green: 0.161, blue: 0.141) }
    /// Destructive stop control (ink and background).
    static var stopText: Color { light ? MirsaPalette.danger : Color(red: 0.898, green: 0.282, blue: 0.302) }
    static var stopBG: Color { light ? MirsaPalette.danger.opacity(0.14) : Color(red: 0.212, green: 0.086, blue: 0.09) }
}

/// One flat card: #18181A, radius 18, hairline border.
struct LCCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(LCPalette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(LCPalette.cardStroke, lineWidth: 1))
    }
}
extension View { func lcCard() -> some View { modifier(LCCard()) } }

/// Full screen install log. Reads only the real state of the shared signing operation.
struct ProjectInstallLogView: View {
    @ObservedObject var signing: PersonalSigningOperation
    let projectID: UUID
    let appName: String
    let close: () -> Void
    @State private var confirmStop = false
    @State private var shareArchive = false

    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    var body: some View {
        ZStack {
            LCPalette.bg.ignoresSafeArea()
            if let state = signing.state, state.projectID == projectID {
                content(state)
            } else {
                Color.clear.onAppear { close() }
            }
        }
        .preferredColorScheme(MirsaPalette.scheme)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityIdentifier("mirsa.project.install-log")
    }

    private func title(_ state: PersonalSigningOperation.State) -> String {
        if state.running { return state.stoppedByUser ? personalText("Stopping…", "جاري الإيقاف…") : personalText("Processing", "جاري المعالجة") }
        if state.stage == .handedOff { return personalText("Sent to iOS", "انرسل إلى iOS") }
        return state.stage == .failed ? personalText("Not completed", "ما اكتملت العملية") : personalText("Completed", "اكتمل")
    }

    private func content(_ state: PersonalSigningOperation.State) -> some View {
        VStack(spacing: 14) {
            HStack {
                Image(systemName: "text.alignleft").font(.subheadline.weight(.semibold)).foregroundStyle(LCPalette.mint)
                    .frame(width: 40, height: 40).background(LCPalette.mintWell, in: Circle())
                Spacer()
                Text(title(state)).font(.headline)
                Spacer()
                Button { close() } label: {
                    Text(state.running ? personalText("In background", "في الخلفية") : personalText("Close", "إغلاق"))
                        .font(.footnote.weight(.semibold)).foregroundStyle(LCPalette.mint)
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(LCPalette.mintChip, in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("mirsa.project.install-log.close")
            }
            HStack(spacing: 12) {
                elapsed(state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PersonalSigningLabels.stage(state.stage)).font(.subheadline.weight(.bold))
                    Text(appName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if state.running { ProgressView() }
                else if state.stage == .failed { Image(systemName: "xmark.circle.fill").foregroundStyle(LCPalette.red) }
                else { Image(systemName: "checkmark.circle.fill").foregroundStyle(LCPalette.green) }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(LCPalette.pill)
                    Capsule().fill(state.stage == .failed ? LCPalette.red : LCPalette.mint)
                        .frame(width: max(0, geo.size.width * min(1, max(0, state.overallFraction))))
                }
            }.frame(height: 3)
            HStack {
                Text(personalText("Processing log", "سجل المعالجة")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = state.log.map { line in
                        Self.clock.string(from: line.time) + " " + line.level + " " + line.source + " " + line.text
                    }.joined(separator: "\n")
                } label: {
                    Label(personalText("Copy log", "نسخ السجل"), systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }.buttonStyle(.plain).foregroundStyle(LCPalette.mint)
                    .accessibilityIdentifier("mirsa.project.install-log.copy")
            }
            logList(state)
            if state.running {
                Button { confirmStop = true } label: {
                    Text(state.stoppedByUser ? personalText("Stopping at next checkpoint…", "الإيقاف عند النقطة الآمنة التالية…") : personalText("Stop", "إيقاف")).font(.subheadline.weight(.semibold)).foregroundStyle(LCPalette.stopText)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(LCPalette.stopBG, in: Capsule())
                }.buttonStyle(.plain).disabled(state.stoppedByUser).accessibilityIdentifier("mirsa.project.install-log.stop")
                Text(PersonalSigningLabels.weighted).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if !state.running, let archive = state.signedArchive {
                HStack {
                    Button(personalText("Install later", "التثبيت لاحقاً"), action: close)
                        .accessibilityIdentifier("mirsa.project.install-log.later")
                    Spacer()
                    Button(personalText("Share IPA", "مشاركة IPA")) { shareArchive = true }
                        .accessibilityIdentifier("mirsa.project.install-log.share")
                }.font(.subheadline.weight(.semibold)).tint(LCPalette.mint)
                Text(personalText("Signed IPA saved in this project. Sharing does not confirm installation.", "الـ IPA الموقّع محفوظ بالمشروع. المشاركة مو تأكيد للتثبيت."))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Color.clear.frame(height: 0).sheet(isPresented: $shareArchive) { PersonalSignedShare(url: archive) }
            }
            if !state.running, state.stage == .handedOff {
                Text(personalText("Handed off to the iOS installer. iOS finishes the installation; Mirsa cannot confirm it.", "انسلّم التثبيت لنظام iOS. النظام بيكمل التثبيت وMirsa ما بيقدر يأكده."))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        .confirmationDialog(personalText("Stop signing?", "إيقاف التوقيع؟"), isPresented: $confirmStop, titleVisibility: .visible) {
            Button(personalText("Stop", "إيقاف"), role: .destructive) { signing.stop() }
            Button(personalText("Keep going", "كمّل"), role: .cancel) {}
        } message: {
            Text(personalText("Stops at the next safe checkpoint, not immediately. A request already sent to iOS cannot be recalled. Any signed IPA already saved is kept.", "بيتوقف عند النقطة الآمنة التالية، مو فوراً. طلب وصل لـ iOS ما فينا نسحبه. أي IPA موقّع ومحفوظ بيضل موجود."))
        }
    }

    @ViewBuilder private func elapsed(_ state: PersonalSigningOperation.State) -> some View {
        if state.running {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(Self.mmss(ctx.date.timeIntervalSince(state.startedAt)))
            }.font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        } else {
            Text(Self.mmss((state.log.last?.time ?? state.startedAt).timeIntervalSince(state.startedAt)))
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    private static func mmss(_ t: TimeInterval) -> String {
        let s = max(0, Int(t)); return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func logList(_ state: PersonalSigningOperation.State) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(state.log) { line in
                        (Text(Self.clock.string(from: line.time) + " " + line.level + " ").foregroundStyle(.secondary)
                            + Text(line.source + " ").foregroundStyle(line.level == "E" ? LCPalette.red : (line.level == "W" ? MirsaPalette.warning : LCPalette.mint))
                            + Text(line.text).foregroundStyle(MirsaPalette.textPrimary.opacity(0.9)))
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }.padding(12)
            }
            .background(LCPalette.logBG, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onChange(of: state.log.count) { _ in
                if let last = state.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            // Reopening the log from the background starts at the newest line, not the top.
            .onAppear { if let last = state.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
    }
}
