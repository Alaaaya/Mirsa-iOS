import SwiftUI

/// Compact, glass-styled building blocks for the injected add-ons list.
/// Deliberately dependency-free so the CI simulator fixture compiles the exact production views.
/// Dark themes keep the original glass values; light themes take ink, accent,
/// surfaces and hairlines from MirsaPalette so the card stays readable when the
/// project page follows a light theme.
enum AddonTheme {
    private static var light: Bool { MirsaPalette.scheme == .light }
    static var ink: Color { light ? MirsaPalette.textPrimary : Color(red: 0.96, green: 0.95, blue: 0.93) }
    static var muted: Color { light ? MirsaPalette.textSecondary : Color(red: 0.62, green: 0.63, blue: 0.67) }
    static var gold: Color { light ? MirsaPalette.accent : Color(red: 0.86, green: 0.72, blue: 0.43) }
    /// Ink on an accent-filled pill (the Add button).
    static var onGold: Color { light ? MirsaPalette.onAccent : .black }
    static var danger: Color { light ? MirsaPalette.danger : Color(red: 1, green: 0.27, blue: 0.23) }
    static var glassTint: Color { light ? MirsaPalette.row : Color.white.opacity(0.06) }
    static var stroke: Color { light ? MirsaPalette.stroke : Color.white.opacity(0.11) }
}

struct AddonMethodOption: Identifiable, Equatable {
    var id: String
    var title: String
    var icon: String
    var selected: Bool
    var enabled: Bool = true
    var disabledReason: String? = nil
}

/// Section title with a small icon toolbar (add pill, export, import, delete all).
struct AddonsSectionHeader<AddControl: View>: View {
    var title: String
    var icon: String = "puzzlepiece.extension.fill"
    var canDeleteAll: Bool = true
    var importLabel: String
    var deleteAllLabel: String
    var onImport: () -> Void
    var onDeleteAll: () -> Void
    @ViewBuilder var addControl: () -> AddControl
    var exportControl: AnyView? = nil
    var exportLabel: String = ""

    var body: some View {
        HStack(spacing: 8) {
            // One line: the title scales down instead of wrapping into the buttons.
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.bold)).foregroundStyle(AddonTheme.ink)
                .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
            Spacer(minLength: 4)
            addControl()
                .font(.caption.weight(.semibold)).foregroundStyle(AddonTheme.onGold)
                .lineLimit(1)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(AddonTheme.gold, in: Capsule())
            if let exportControl { exportControl.modifier(AddonToolbarIcon(label: exportLabel)) }
            Button(action: onImport) { Image(systemName: "square.and.arrow.down") }
                .modifier(AddonToolbarIcon(label: importLabel))
            Button(role: .destructive, action: onDeleteAll) { Image(systemName: "trash") }
                .modifier(AddonToolbarIcon(label: deleteAllLabel, tint: AddonTheme.danger))
                .disabled(!canDeleteAll).opacity(canDeleteAll ? 1 : 0.4)
        }
    }
}

struct AddonToolbarIcon: ViewModifier {
    var label: String
    var tint: Color = AddonTheme.ink
    func body(content: Content) -> some View {
        content.font(.footnote.weight(.semibold)).foregroundStyle(tint)
            .frame(width: 34, height: 32)
            .background(AddonTheme.glassTint, in: Circle())
            .overlay(Circle().stroke(AddonTheme.stroke, lineWidth: 0.5))
            .accessibilityLabel(label)
    }
}

/// One-time small explanation, dismissible.
struct AddonExplainer: View {
    var text: String
    var onDismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(AddonTheme.gold)
            Text(text).font(.caption).foregroundStyle(AddonTheme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onDismiss) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                .foregroundStyle(AddonTheme.muted).frame(width: 28, height: 28)
        }
        .padding(10)
        .background(AddonTheme.glassTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AddonTheme.stroke, lineWidth: 0.5))
    }
}

/// Single compact row. Name in bold, muted one-line subtitle with a small chevron, red minus on the opposite side.
/// Tapping the subtitle opens a blurred popover whose content is supplied by the caller.
struct AddonRow<PopoverContent: View>: View {
    @Environment(\.layoutDirection) private var layoutDirection
    var title: String
    var subtitle: String
    var removeLabel: String
    var onRemove: () -> Void
    var startOpen = false
    @ViewBuilder var popoverContent: () -> PopoverContent
    @State private var open = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(AddonTheme.ink).lineLimit(1)
                Button { open = true } label: {
                    HStack(spacing: 4) {
                        Text(subtitle).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .font(.caption).foregroundStyle(AddonTheme.muted)
                    .frame(minHeight: 28, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .popover(isPresented: $open, arrowEdge: .top) {
                    ScrollView { VStack(alignment: .leading, spacing: 2) { popoverContent() }.padding(8) }
                        .frame(minWidth: 260, idealWidth: 300, maxHeight: 420)
                        .background(.ultraThinMaterial)
                        .environment(\.layoutDirection, layoutDirection)
                        .presentationCompactAdaptation(.popover)
                }
            }
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(AddonTheme.danger)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(removeLabel)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(AddonTheme.glassTint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AddonTheme.stroke, lineWidth: 0.5))
        .task {
            guard startOpen else { return }
            // Fixture-only initial presentation must wait for the host window.
            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
            open = true
        }
    }
}

/// Popover list of methods with a checkmark on the selected one.
struct AddonMethodList: View {
    var options: [AddonMethodOption]
    var onPick: (AddonMethodOption) -> Void
    /// When every option is disabled for the same reason (target scan running,
    /// failed or an arm64e app), print that sentence once above the list
    /// instead of repeating it under each row.
    private var sharedReason: String? {
        guard !options.isEmpty, options.allSatisfy({ !$0.enabled }),
              let first = options.first?.disabledReason, !first.isEmpty,
              options.allSatisfy({ $0.disabledReason == first }) else { return nil }
        return first
    }
    var body: some View {
        if let sharedReason {
            Text(sharedReason).font(.caption2).foregroundStyle(MirsaPalette.warning)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
        }
        ForEach(options) { o in
            VStack(alignment: .leading, spacing: 2) {
                Button { onPick(o) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: o.icon).frame(width: 22).foregroundStyle(AddonTheme.gold)
                        Text(o.title).font(.subheadline).foregroundStyle(AddonTheme.ink).multilineTextAlignment(.leading)
                            .lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 8)
                        if o.selected { Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(AddonTheme.gold) }
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!o.enabled).opacity(o.enabled ? 1 : 0.4)
                if sharedReason == nil, !o.enabled, let reason = o.disabledReason, !reason.isEmpty {
                    Text(reason).font(.caption2).foregroundStyle(MirsaPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 32).padding(.bottom, 4)
                }
            }
        }
    }
}

/// Popover action (order, share, target, replace) with an icon.
struct AddonPopoverAction: View {
    var title: String
    var icon: String
    var enabled: Bool = true
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(AddonTheme.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }
}

struct AddonPopoverDivider: View {
    var body: some View { Rectangle().fill(AddonTheme.stroke).frame(height: 0.5).padding(.vertical, 4) }
}
