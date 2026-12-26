import Foundation
import SwiftUI
import WidgetKit

// MARK: - Live Activity for renewal & install progress (same existing extension)

struct MirsaRenewalLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MirsaRenewalAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Mirsa", systemImage: "arrow.clockwise").font(.subheadline.bold())
                        .foregroundStyle(Color(red: 0.30, green: 0.86, blue: 0.78))
                    Spacer()
                    Text("\(context.state.completed)/\(context.state.total)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                }
                Text(context.state.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                if let progress = context.state.progress {
                    ProgressView(value: progress).tint(Color(red: 0.30, green: 0.86, blue: 0.78))
                } else {
                    ProgressView().tint(Color(red: 0.30, green: 0.86, blue: 0.78))
                }
                Text(context.state.done ? ws("Done", "تم", "Erledigt", "تەواو", "Qediya") : ws("In progress", "عم يشتغل", "Läuft", "لە بەردەوامیدایە", "Berdeste"))
                    .font(.caption2).foregroundStyle(.white.opacity(0.75))
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.10))
            .activitySystemActionForegroundColor(.white)
            .environment(\.layoutDirection, .leftToRight)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Mirsa", systemImage: "arrow.clockwise").font(.headline)
                        .foregroundStyle(Color(red: 0.30, green: 0.86, blue: 0.78))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.completed)/\(context.state.total)").font(.caption.bold()).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.title).font(.caption).lineLimit(1)
                        if let progress = context.state.progress { ProgressView(value: progress) }
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.clockwise").foregroundStyle(Color(red: 0.30, green: 0.86, blue: 0.78))
            } compactTrailing: {
                Text("\(context.state.completed)/\(context.state.total)").font(.caption2.bold()).monospacedDigit()
            } minimal: {
                Image(systemName: "arrow.clockwise").foregroundStyle(Color(red: 0.30, green: 0.86, blue: 0.78))
            }
            .widgetURL(URL(string: "mirsa://ai/renew"))
            .keylineTint(Color(red: 0.30, green: 0.86, blue: 0.78))
        }
    }
}

// Home-screen widget inside the EXISTING MirsaLiveActivity extension bundle.
// No new bundle ID, no new target: it shares the already-used App Group.

private func ws(_ en: String, _ ar: String, _ de: String, _ ckb: String, _ kmr: String) -> String {
    let lang = (Locale.preferredLanguages.first ?? "en").lowercased()
    if lang.hasPrefix("ar") { return ar }
    if lang.hasPrefix("de") { return de }
    if lang.hasPrefix("ckb") { return ckb }
    if lang.hasPrefix("kmr") { return kmr }
    return en
}

struct MirsaExpiryEntry: TimelineEntry {
    let date: Date
    let snapshot: MirsaExpiryWidgetSnapshot?
}

struct MirsaExpiryProvider: TimelineProvider {
    func placeholder(in context: Context) -> MirsaExpiryEntry {
        MirsaExpiryEntry(date: Date(), snapshot: MirsaExpiryWidgetSnapshot(generatedAt: Date(), items: [
            MirsaExpiryWidgetItem(name: "Mirsa", bundleID: nil, kind: "certificate", expiresAt: Date().addingTimeInterval(3 * 86_400)),
            MirsaExpiryWidgetItem(name: "App", bundleID: nil, kind: "app", expiresAt: Date().addingTimeInterval(30 * 3600)),
        ]))
    }

    func getSnapshot(in context: Context, completion: @escaping (MirsaExpiryEntry) -> Void) {
        completion(MirsaExpiryEntry(date: Date(), snapshot: MirsaExpiryWidgetStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MirsaExpiryEntry>) -> Void) {
        let now = Date()
        let entry = MirsaExpiryEntry(date: now, snapshot: MirsaExpiryWidgetStore.load())
        let next = Calendar.current.date(byAdding: .hour, value: 1, to: now) ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct MirsaExpiryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MirsaExpiryWidget", provider: MirsaExpiryProvider()) { entry in
            MirsaExpiryWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(red: 0.09, green: 0.10, blue: 0.14), Color(red: 0.05, green: 0.055, blue: 0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("Mirsa")
        .description(ws("Days remaining and renew", "الأيام المتبقية والتجديد", "Verbleibende Tage & erneuern", "ڕۆژە ماوەکان و نوێکردنەوە", "Rojên mayî û nûkirin"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct MirsaExpiryWidgetView: View {
    let entry: MirsaExpiryEntry

    private var ranked: [(item: MirsaExpiryWidgetItem, days: Int)] {
        let now = entry.date
        return (entry.snapshot?.items ?? []).map { item in
            (item, Int(ceil(item.expiresAt.timeIntervalSince(now) / 86_400)))
        }.sorted { $0.1 < $1.1 }
    }

    private func color(for days: Int) -> Color {
        if days < 0 { return Color(red: 1.0, green: 0.36, blue: 0.40) }
        if days <= 2 { return Color(red: 1.0, green: 0.65, blue: 0.25) }
        return Color(red: 0.42, green: 0.85, blue: 0.60)
    }

    private func daysText(_ days: Int) -> String {
        if days < 0 { return ws("expired", "منتهي", "abgelaufen", "بەسەرچوو", "qediyaye") }
        if days == 0 { return ws("today", "اليوم", "heute", "ئەمڕۆ", "îro") }
        return ws("\(days) d", "\(days) يوم", "\(days) T", "\(days) ڕۆژ", "\(days) roj")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mirsa")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
                if let url = MirsaExpiryWidgetStore.renewURL(appID: ranked.first?.item.bundleID) {
                    // Opens Mirsa only; renewal is queued as an approval request there.
                    Link(destination: url) {
                        Text(ws("Renew", "تجديد", "Erneuern", "نوێکردنەوە", "Nû bike"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(red: 0.49, green: 0.38, blue: 1.0), in: Capsule())
                    }
                    .accessibilityLabel(ws("Renew (asks your approval)", "تجديد (بيطلب موافقتك)", "Erneuern (fragt deine Freigabe)", "نوێکردنەوە (پەسەندکردنت داوا دەکات)", "Nû bike (pejirandina te dixwaze)"))
                }
            }
            if ranked.isEmpty {
                Spacer(minLength: 0)
                Text(ws("Open Mirsa to load expiry times.", "افتح مرسى لتحميل مواعيد الانتهاء.", "Öffne Mirsa, um Ablaufzeiten zu laden.", "میرسا بکەرەوە بۆ بارکردنی کاتی بەسەرچوون.", "Mirsa veke da demên qedandinê bar bikin."))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
            } else {
                ForEach(Array(ranked.prefix(4).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        Circle().fill(color(for: row.days)).frame(width: 7, height: 7)
                        Text(row.item.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(daysText(row.days))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(color(for: row.days))
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
    }
}
