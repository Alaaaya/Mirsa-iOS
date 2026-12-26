import SwiftUI

// MARK: - Settings › Motion
//
// Written from scratch for Mirsa.
//
// One primary motion style (single selection) plus any number of add-on interactive
// effects (multi-select), with a live preview card at the top so each style and
// effect can be felt immediately inside Settings.

struct MirsaMotionSettingsSection: View {
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @ObservedObject private var languageStore = AppLanguageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var language: MirsaMotionLanguage { MirsaMotionLanguage.from(languageStore.current.rawValue) }
    private var direction: LayoutDirection { language.isRTL ? .rightToLeft : .leftToRight }
    private var style: MirsaMotionStyle { MirsaMotionStyle.resolve(raw: styleRaw) }
    private var effects: MirsaMotionEffects { MirsaMotionEffects.resolve(raw: effectsRaw) }

    private func t(_ key: MirsaMotionStringKey) -> String { MirsaMotionStrings.t(key, language) }

    var body: some View {
        Section {
            MirsaMotionPreviewCard()
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

            Text(t(.styleHeader))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MirsaPalette.textSecondary)

            ForEach(MirsaMotionStyle.allCases) { option in
                Button {
                    styleRaw = option.rawValue
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(option == style ? MirsaPalette.accent : MirsaPalette.textSecondary)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t(option.titleKey))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MirsaPalette.textPrimary)
                            Text(t(option.detailKey))
                                .font(.caption)
                                .foregroundStyle(MirsaPalette.textSecondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 8)
                        if option == style {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(MirsaPalette.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(option == style ? .isSelected : [])
                .accessibilityIdentifier("motion-style-" + option.rawValue)
            }

            Text(t(.effectsHeader))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MirsaPalette.textSecondary)
                .padding(.top, 4)

            ForEach(MirsaMotionEffects.ordered, id: \.rawValue) { option in
                Toggle(isOn: Binding(
                    get: { effects.contains(option) },
                    set: { on in effectsRaw = MirsaMotionEffects.updated(effects, option: option, on: on).encoded }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(t(option.titleKey), systemImage: option.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MirsaPalette.textPrimary)
                        Text(t(option.detailKey))
                            .font(.caption)
                            .foregroundStyle(MirsaPalette.textSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                .tint(MirsaPalette.tint)
                .accessibilityIdentifier("motion-effect-" + option.token)
            }

            if reduceMotion {
                Text(t(.reduceMotionNote))
                    .font(.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
        } header: {
            Text(t(.settingsTitle))
        } footer: {
            Text(t(.effectsFooter))
                .foregroundStyle(MirsaPalette.textSecondary)
        }
        .environment(\.layoutDirection, direction)
    }
}

// MARK: - Live preview card

/// Small card that replays the selected style and effects when the style changes or
/// when the owner taps "Play preview": staggered three-card entrance, hero glyph,
/// press ripple/sheen, progress → checkmark morph, ambient harbor, deck layers,
/// long-press reveal and gyro parallax all read the same persisted settings.
struct MirsaMotionPreviewCard: View {
    @AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue
    @AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded
    @ObservedObject private var languageStore = AppLanguageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var heroNS
    @State private var run = 0
    @State private var progress: Double = 0.35
    @State private var expanded = false

    private var language: MirsaMotionLanguage { MirsaMotionLanguage.from(languageStore.current.rawValue) }
    private var style: MirsaMotionStyle { MirsaMotionStyle.resolve(raw: styleRaw) }
    private var preset: MirsaMotionPreset { MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion) }
    private func t(_ key: MirsaMotionStringKey) -> String { MirsaMotionStrings.t(key, language) }

    var body: some View {
        let active = MirsaMotionEffects.effective(MirsaMotionEffects.resolve(raw: effectsRaw), reduceMotion: reduceMotion)
        let heroOn = active.contains(.heroTransitions)
        let done = MirsaMotionProgress.isComplete(progress)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(t(.previewTitle), systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer(minLength: 8)
                Text(done ? t(.previewDone) : t(.previewInstalling))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(done ? MirsaPalette.success : MirsaPalette.textSecondary)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(MirsaPalette.textPrimary.opacity(0.06))
                MirsaAmbientHarbor(active: !done)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(MirsaPalette.textPrimary.opacity(0.12))
                                .frame(width: 34, height: 34)
                                .overlay(Image(systemName: ["square.stack.3d.up.fill", "bolt.fill", "checkmark"][i])
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(MirsaPalette.textSecondary))
                                .mirsaAppear(delay: Double(i) * preset.stagger)
                        }
                        Spacer(minLength: 0)
                    }
                    .id("motion-preview-grid-\(run)")
                    HStack(spacing: 12) {
                        heroGlyph(size: expanded ? 58 : 44, enabled: heroOn)
                            .modifier(MirsaDynamicSymbol(trigger: expanded ? 1 : 0))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Mirsa")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(MirsaPalette.textPrimary)
                            Text(t(.previewInstalling))
                                .font(.caption)
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                        Spacer(minLength: 0)
                        MirsaProgressCheck(progress: progress, diameter: 44)
                    }
                    Button { replay() } label: {
                        Text(t(.previewReplay))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MirsaPalette.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .appsGlassCapsule(tint: MirsaPalette.accent)
                    }
                    .buttonStyle(.mirsaPress)
                    .accessibilityIdentifier("motion-preview-replay")
                    .accessibilityLabel(t(.previewReplay))
                }
                .padding(14)
            }
            .frame(minHeight: 150)
            .mirsaParallax(depth: 5)
            .mirsaDeckCard(cornerRadius: 20)
            .mirsaPressReveal(cornerRadius: 20)
            if reduceMotion || style.isOff {
                Text(t(reduceMotion ? .reduceMotionNote : .effectsFooter))
                    .font(.caption2)
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
        }
        .padding(.vertical, 4)
        .environment(\.layoutDirection, language.isRTL ? .rightToLeft : .leftToRight)
        .onAppear { replay() }
        .onChange(of: styleRaw) { _, _ in replay() }
        .onChange(of: effectsRaw) { _, _ in replay() }
    }

    private func heroGlyph(size: CGFloat, enabled: Bool) -> some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(MirsaPalette.accentGradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: "shippingbox.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white))
            .mirsaHero(id: "motion-preview-hero", in: heroNS, enabled: enabled)
    }

    private func replay() {
        run += 1
        expanded.toggle()
        if reduceMotion || style.isOff {
            progress = 1
            return
        }
        progress = 0.35
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(MirsaMotion.animation(for: .select, reduceMotion: reduceMotion, style: style)) {
                progress = 1
            }
        }
    }
}
