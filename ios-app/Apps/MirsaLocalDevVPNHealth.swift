import SwiftUI

/// Pure local renewal & certificate/profile expiry health evaluator.
/// General renewal in Mirsa uses LocalDevVPN + pairing file (never sends secrets over network).
enum MirsaRenewalHealth {
    enum Status: String, Codable, Sendable {
        case healthy
        case expiringSoon
        case critical
        case expired
        case unknown
    }

    struct Assessment: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let label: String
        let status: Status
        let expiresAt: Date?
        let hoursRemaining: Int?
        let daysRemaining: Int?
        let needsRenewalNow: Bool
        let recommendation: String
    }

    /// Evaluates an expiry date relative to `now`.
    /// - Healthy: > 72 hours remaining
    /// - Expiring Soon: 24–72 hours remaining
    /// - Critical: 0–24 hours remaining
    /// - Expired: <= 0 hours remaining
    static func assess(
        id: String = "default",
        label: String,
        expiresAt: Date?,
        now: Date = Date()
    ) -> Assessment {
        guard let expiresAt else {
            return Assessment(
                id: id,
                label: label,
                status: .unknown,
                expiresAt: nil,
                hoursRemaining: nil,
                daysRemaining: nil,
                needsRenewalNow: false,
                recommendation: tr5(
                    "Expiry date unavailable. Re-check certificate details before installing.",
                    "تاريخ الانتهاء غير متوفر. تحقّق من تفاصيل الشهادة قبل التثبيت.",
                    de: "Ablaufdatum unbekannt. Zertifikat vor der Installation prüfen.",
                    ckb: "بەرواری بەسەرچوون نادیارە. پێش دامەزراندن شەهادەکە بپشکنە.",
                    kmr: "Dîroka qedandinê ne diyar e. Berî sazkirinê sertîfîkayê kontrol bike."
                )
            )
        }

        let seconds = expiresAt.timeIntervalSince(now)
        let hours = Int(floor(seconds / 3600))
        let days = Int(ceil(seconds / 86_400))

        if seconds <= 0 {
            return Assessment(
                id: id,
                label: label,
                status: .expired,
                expiresAt: expiresAt,
                hoursRemaining: 0,
                daysRemaining: 0,
                needsRenewalNow: true,
                recommendation: tr5(
                    "Expired. Enable LocalDevVPN, verify your pairing file, and renew now.",
                    "منتهية الصلاحية. فعّل LocalDevVPN وتأكد من ملف الاقتران وجدّد الآن.",
                    de: "Abgelaufen. LocalDevVPN aktivieren, Pairing prüfen und jetzt erneuern.",
                    ckb: "بەسەرچووە. LocalDevVPN چالاک بکە و جووتکردن بپشکنە و ئێستا نوێی بکەرەوە.",
                    kmr: "Qediya ye. LocalDevVPN çalak bike, cotkirinê kontrol bike û niha nû bike."
                )
            )
        } else if hours <= 24 {
            let h = max(1, hours)
            let arHours: String
            switch h {
            case 1: arHours = "ساعة واحدة"
            case 2: arHours = "ساعتين"
            case 3...10: arHours = "\(h) ساعات"
            default: arHours = "\(h) ساعة"
            }
            return Assessment(
                id: id,
                label: label,
                status: .critical,
                expiresAt: expiresAt,
                hoursRemaining: hours,
                daysRemaining: max(1, days),
                needsRenewalNow: true,
                recommendation: tr5(
                    "Less than \(h) hour(s) left. Renew now with LocalDevVPN active.",
                    "تبقّى أقل من \(arHours). جدّد الآن مع تشغيل LocalDevVPN.",
                    de: "Weniger als \(h) Stunde(n) übrig. Mit LocalDevVPN jetzt erneuern.",
                    ckb: "کەمتر لە \(h) کاتژمێر ماوە. ئێستا بە LocalDevVPN نوێی بکەرەوە.",
                    kmr: "Kêmtir ji \(h) saet(an) maye. Niha bi LocalDevVPN nû bike."
                )
            )
        } else if hours <= 72 {
            let d = max(1, days)
            let arDays = d == 1 ? "يوم واحد" : (d == 2 ? "يومين" : (d <= 10 ? "\(d) أيام" : "\(d) يوم"))
            return Assessment(
                id: id,
                label: label,
                status: .expiringSoon,
                expiresAt: expiresAt,
                hoursRemaining: hours,
                daysRemaining: d,
                needsRenewalNow: true,
                recommendation: tr5(
                    "Expiring in ~\(d) day(s). Schedule a LocalDevVPN renewal soon.",
                    "تنتهي خلال ~\(arDays). خطّط للتجديد عبر LocalDevVPN قريباً.",
                    de: "Läuft in ~\(d) Tag(en) ab. Bald über LocalDevVPN erneuern.",
                    ckb: "لە ~\(d) ڕۆژدا بەسەردەچێت. بەم زووانە بە LocalDevVPN نوێی بکەرەوە.",
                    kmr: "Di ~\(d) roj(an) de diqede. Di demeke nêzîk de bi LocalDevVPN nû bike."
                )
            )
        } else {
            let d = max(1, days)
            let arDays = d == 1 ? "يوم واحد" : (d == 2 ? "يومين" : (d <= 10 ? "\(d) أيام" : "\(d) يوم"))
            return Assessment(
                id: id,
                label: label,
                status: .healthy,
                expiresAt: expiresAt,
                hoursRemaining: hours,
                daysRemaining: d,
                needsRenewalNow: false,
                recommendation: tr5(
                    "Healthy — \(d) day(s) remaining before renewal is needed.",
                    "سليمة — متبقي \(arDays) قبل الحاجة للتجديد.",
                    de: "In Ordnung — noch \(d) Tag(e) bis zur Erneuerung.",
                    ckb: "باشە — \(d) ڕۆژ ماوە پێش نوێکردنەوە.",
                    kmr: "Baş e — \(d) roj mane berî nûkirinê."
                )
            )
        }
    }

    /// Returns the most urgent assessment across a list of apps/profiles.
    static func mostUrgent(_ items: [Assessment]) -> Assessment? {
        items.min { lhs, rhs in
            let rank: (Status) -> Int = {
                switch $0 {
                case .expired: return 0
                case .critical: return 1
                case .expiringSoon: return 2
                case .unknown: return 3
                case .healthy: return 4
                }
            }
            let lr = rank(lhs.status)
            let rr = rank(rhs.status)
            if lr != rr { return lr < rr }
            return (lhs.hoursRemaining ?? Int.max) < (rhs.hoursRemaining ?? Int.max)
        }
    }
}

/// Standalone 5-language SwiftUI card ready to embed in Pairing / Settings / Dashboard.
struct MirsaRenewalHealthCard: View {
    let items: [MirsaRenewalHealth.Assessment]
    var onOpenRenewal: (() -> Void)? = nil

    private var dir: LayoutDirection {
        (AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani) ? .rightToLeft : .leftToRight
    }

    var body: some View {
        let urgent = MirsaRenewalHealth.mostUrgent(items)
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: icon(for: urgent?.status ?? .unknown))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color(for: urgent?.status ?? .unknown))
                Text(tr5("Renewal Health", "صحة التجديد والصلاحية",
                         de: "Erneuerungsstatus", ckb: "تەندروستی نوێکردنەوە", kmr: "Rewşa Nûkirinê"))
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                if let urgent, urgent.needsRenewalNow, let onOpenRenewal {
                    Button(tr5("Renew", "تجديد", de: "Erneuern", ckb: "نوێکردنەوە", kmr: "Nû bike")) {
                        onOpenRenewal()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("mirsa-renewal-health-action")
                }
            }

            if items.isEmpty {
                Text(tr5("No active signed profiles or certificates to monitor yet.",
                         "لا توجد شهادات أو بروفايلات موقّعة للمراقبة حالياً.",
                         de: "Noch keine aktiven Profile zur Überwachung.",
                         ckb: "هێشتا هیچ پرۆفایلێکی چالاک نییە.",
                         kmr: "Hîn tu profîlên çalak tune ne."))
                    .font(.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
            } else {
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(color(for: item.status))
                            .frame(width: 8, height: 8)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MirsaPalette.textPrimary)
                                Spacer()
                                if let days = item.daysRemaining {
                                    Text(item.status == .expired
                                         ? tr5("Expired", "منتهية", de: "Abgelaufen", ckb: "بەسەرچووە", kmr: "Qediya")
                                         : String(format: tr5("%dd", "%d ي", de: "%d T.", ckb: "%d ڕۆژ", kmr: "%d r"), days))
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .foregroundStyle(color(for: item.status))
                                }
                            }
                            Text(item.recommendation)
                                .font(.caption)
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                }
            }
        }
        .padding(MirsaSpacing.m)
        .mirsaCard()
        .environment(\.layoutDirection, dir)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-renewal-health-card")
    }

    private func icon(for status: MirsaRenewalHealth.Status) -> String {
        switch status {
        case .healthy: return "checkmark.seal.fill"
        case .expiringSoon: return "clock.badge.exclamationmark"
        case .critical: return "exclamationmark.triangle.fill"
        case .expired: return "xmark.seal.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    private func color(for status: MirsaRenewalHealth.Status) -> Color {
        switch status {
        case .healthy: return .green
        case .expiringSoon: return .yellow
        case .critical: return .orange
        case .expired: return .red
        case .unknown: return .secondary
        }
    }
}
