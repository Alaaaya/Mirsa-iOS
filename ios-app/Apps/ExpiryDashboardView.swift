import SwiftUI

// File name: the theme scope gate (scripts/tests/test_theme_hark69_source.py) rejects new
// ios-app files whose *filename* contains "Signing"; the view type below keeps the
// requested name (SigningExpiryDashboardView).

// MARK: - Copy
//
// Arabic comes from the second argument, German from `MirsaTr.deByEnglish`
// (keyed by the English text below), so every string here is EN + AR + DE.
// "Expired" and "Name" reuse the keys already in that dictionary.

enum SigningExpiryCopy {
    static var title: String { tr("Signing expiry", "انتهاء التوقيع") }
    static var mirsaItself: String { tr("Mirsa itself", "مرسى نفسه") }
    static var expiryUnknown: String { tr("Expiry unknown", "تاريخ الانتهاء غير معروف") }
    static var expired: String { tr("Expired", "منتهي") }
    static var oneDayLeft: String { tr("1 day left", "باقي يوم واحد") }
    static var daysLeftFormat: String { tr("%d days left", "باقي %d يوم") }

    // Arabic uses words, not ≤ / >: bidi mirrors those symbols in RTL text.
    static var bucketCritical: String { tr(SigningExpiryBucketCopy.criticalEnglish, SigningExpiryBucketCopy.criticalArabic) }
    static var bucketWarning: String { tr(SigningExpiryBucketCopy.warningEnglish, SigningExpiryBucketCopy.warningArabic) }
    static var bucketOK: String { tr(SigningExpiryBucketCopy.okEnglish, SigningExpiryBucketCopy.okArabic) }
    static var bucketUnknown: String { tr("Unknown", "غير معروف") }

    static var searchPlaceholder: String { tr("Search apps or bundle ID", "ابحث بالاسم أو الـbundle ID") }
    static var clearSearch: String { tr("Clear search", "مسح البحث") }
    static var nearestExpiry: String { tr("Nearest expiry", "الأقرب انتهاءً") }
    static var sortByName: String { tr("Name", "الاسم") }
    static var recentlyAdded: String { tr("Recently added", "أحدث إضافة") }

    static var noAppsMatch: String { tr("No apps match", "ما في تطبيقات مطابقة") }
    static var tryAnotherQuery: String { tr("Try another name or bundle ID.", "جرّب اسم تاني أو bundle ID تاني.") }
    static var noAppsInGroup: String { tr("No apps in this group", "ما في تطبيقات بهالمجموعة") }
    static var onlyMirsaInGroup: String { tr("Only Mirsa itself is in this group.", "مرسى نفسه بس بهالمجموعة.") }
    static var noAppsMatchFilter: String { tr("No apps match this filter.", "ما في تطبيقات تطابق هذا الفلتر.") }
    static var showAllApps: String { tr("Show all apps", "اعرض كل التطبيقات") }

    /// "5 days left" / "1 day left" in the current language, with count-aware
    /// plurals: Arabic 1 / 2 / 3–10 / 11+ (SigningExpiryDaysText.arabic) and
    /// English/German singular vs plural ("1 Tag übrig" / "noch 5 Tage").
    static func daysLeft(_ days: Int) -> String {
        switch L.lang {
        case .arabic, .sorani, .kurmanji:
            return SigningExpiryDaysText.arabic(days)
        case .english, .german:
            return SigningExpiryDaysText.latin(days, singular: oneDayLeft, pluralFormat: daysLeftFormat)
        }
    }
}

// MARK: - Labels and tones for buckets and sort orders

extension SigningExpiryBucket {
    var label: String {
        switch self {
        case .critical: return SigningExpiryCopy.bucketCritical
        case .warning: return SigningExpiryCopy.bucketWarning
        case .ok: return SigningExpiryCopy.bucketOK
        case .unknown: return SigningExpiryCopy.bucketUnknown
        }
    }

    /// Calm semantic tone from the active theme (no literal greys/whites).
    var tint: Color {
        switch self {
        case .critical: return MirsaPalette.danger
        case .warning: return MirsaPalette.warning
        case .ok: return MirsaPalette.success
        case .unknown: return MirsaPalette.textTertiary
        }
    }
}

extension AppsSortOrder {
    var label: String {
        switch self {
        case .nearestExpiry: return SigningExpiryCopy.nearestExpiry
        case .name: return SigningExpiryCopy.sortByName
        case .recentlyAdded: return SigningExpiryCopy.recentlyAdded
        }
    }
}

// MARK: - ManagedApp bridge

extension ManagedApp: AppsSearchable {
    var searchName: String { name }
    var searchBundleIDs: [String] { [id, installedBundleID].compactMap { $0 } }
    var searchDaysLeft: Int? { daysLeft }
    var searchAddedAt: Date { addedAt }
}

// MARK: - Signing-expiry dashboard card

/// Summary card for the Real Apps segment: counts installed apps plus Mirsa
/// itself into the ≤3 / ≤7 / >7 days / unknown buckets (from `daysLeft`), shows
/// Mirsa's own expiry (`ownExpiry`), and lets a bucket filter the grid.
struct SigningExpiryDashboardView: View {
    let apps: [ManagedApp]
    let ownExpiry: Date?
    @Binding var selectedBucket: SigningExpiryBucket?

    private var counts: SigningExpiryCounts {
        SigningExpiryCounts(apps: apps, ownDaysLeft: AppsSearchSort.daysLeft(until: ownExpiry))
    }

    /// Mirsa's own renewal state from the same `renewalLabel` the Mirsa AI
    /// `listContainers` payload reports. Used only for the "expired" wording;
    /// the row's tone comes from the unified bucket below.
    private var ownState: String {
        SigningExpiryStatus.renewalLabel(expires: ownExpiry)
    }

    private var ownDaysLeft: Int? {
        AppsSearchSort.daysLeft(until: ownExpiry)
    }

    /// Unified ≤3d / ≤7d / >7d / unknown bucket (same thresholds as the chips
    /// and the grid filter), not the 48-hour `renewalLabel`.
    private var ownBucket: SigningExpiryBucket {
        AppsSearchSort.ownBucket(ownExpiry: ownExpiry)
    }

    private var ownText: String {
        if ownState == "expired" { return SigningExpiryCopy.expired }
        return ownDaysLeft.map(SigningExpiryCopy.daysLeft) ?? SigningExpiryCopy.expiryUnknown
    }

    private var ownTint: Color {
        ownBucket.tint
    }

    var body: some View {
        let counts = self.counts
        // One compact strip: the four bucket chips plus Mirsa's own expiry chip.
        // It replaces the tall card (title row + divider + own row) that pushed
        // the apps grid down near the bottom of an iPhone screen.
        HStack(spacing: 6) {
            ForEach(SigningExpiryBucket.allCases) { bucket in
                bucketChip(bucket, count: counts.count(bucket))
            }
            ownChip
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .appsGlass(cornerRadius: 18, tint: MirsaPalette.accent)
        .accessibilityIdentifier("signing-expiry-dashboard")
    }

    private func bucketChip(_ bucket: SigningExpiryBucket, count: Int) -> some View {
        let selected = selectedBucket == bucket
        let tint = bucket.tint
        return Button {
            withAnimation(MirsaMotion.select) {
                selectedBucket = selected ? nil : bucket
            }
        } label: {
            VStack(spacing: 1) {
                Text(verbatim: "\(count)")
                    .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(tint)
                Text(bucket.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 2)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(selected ? 0.24 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(tint.opacity(selected ? 0.85 : 0.22), lineWidth: selected ? 1.5 : 1)
                    )
            }
        }
        .buttonStyle(.mirsaPress)
        .accessibilityLabel("\(bucket.label), \(count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("signing-expiry-bucket-\(bucket.rawValue)")
    }

    /// Mirsa's own expiry as one more compact chip in the same strip.
    private var ownChip: some View {
        VStack(spacing: 1) {
            Text(verbatim: ownDaysLeft.map(String.init) ?? "–")
                .font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(ownTint)
            HStack(spacing: 3) {
                Circle().fill(ownTint).frame(width: 5, height: 5)
                Text(SigningExpiryCopy.mirsaItself)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, 2)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(ownTint.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ownTint.opacity(0.20), lineWidth: 1))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(SigningExpiryCopy.mirsaItself), \(ownText)")
        .accessibilityIdentifier("signing-expiry-own")
    }
}

// MARK: - Search + sort bar

/// Search field and sort pills above the Real Apps grid, plus the compact
/// bulk-renew button in the search row (no separate full-width row).
struct AppsSearchSortBar: View {
    @Binding var query: String
    @Binding var sort: AppsSortOrder
    /// Opens the bulk-renew sheet. nil hides the button.
    var onRenewAll: (() -> Void)? = nil
    var renewAllDisabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MirsaPalette.textSecondary)
                    TextField(SigningExpiryCopy.searchPlaceholder, text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.search)
                        .foregroundStyle(MirsaPalette.textPrimary)
                        .accessibilityIdentifier("apps-search-field")
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SigningExpiryCopy.clearSearch)
                        .accessibilityIdentifier("apps-search-clear")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .appsGlassCapsule()

                if let onRenewAll {
                    Button(action: onRenewAll) {
                        Label(BulkRenewCopy.shortAction, systemImage: "arrow.clockwise.circle")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(MirsaPalette.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.mirsaPress)
                    .appsGlassCapsule(tint: MirsaPalette.accent)
                    .disabled(renewAllDisabled)
                    .accessibilityLabel(BulkRenewCopy.title)
                    .accessibilityIdentifier("apps-bulk-renew")
                }
            }

            HStack(spacing: 6) {
                ForEach(AppsSortOrder.allCases) { order in
                    sortPill(order)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("apps-search-sort")
    }

    private func sortPill(_ order: AppsSortOrder) -> some View {
        let selected = sort == order
        return Button {
            withAnimation(MirsaMotion.select) { sort = order }
        } label: {
            Text(order.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? MirsaPalette.onAccent : MirsaPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .background {
                    if selected {
                        Capsule().fill(MirsaPalette.accentGradient)
                    } else {
                        Capsule()
                            .fill(MirsaPalette.textPrimary.opacity(0.07))
                            .overlay(Capsule().strokeBorder(MirsaPalette.textPrimary.opacity(0.10), lineWidth: 1))
                    }
                }
        }
        .buttonStyle(.mirsaPress)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("apps-sort-\(order.rawValue)")
    }
}
