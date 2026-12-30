import SwiftUI

/// Measures disposable tmp/cache leftovers off the main thread with a bounded walk;
/// live files are preserved and cleanup stays enabled even if size is unknown.
struct MirsaTempCleanRow: View {
    @State private var measurement: MirsaManagedTmp.BoundedSizeMeasurement?
    @State private var measuring = false
    @State private var cleaning = false
    @State private var cleanupResult: String?

    var body: some View {
        Section {
            Button {
                cleanNow()
            } label: {
                HStack {
                    Text(tr("Clean temporary files", "تنظيف الملفات المؤقتة", ckb: "پاککردنەوەی فایلە کاتییەکان", kmr: "Pelên demkî paqij bike"))
                        .foregroundStyle(MirsaPalette.textPrimary)
                    Spacer()
                    if cleaning {
                        ProgressView()
                    } else if let measurement, measurement.known {
                        Text(measurement.formattedText)
                            .foregroundStyle(MirsaPalette.textSecondary)
                            .monospacedDigit()
                    } else if measuring {
                        ProgressView()
                    } else {
                        Text(tr("Not measured", "غير محسوب", ckb: "نەپێوراوە", kmr: "Nehatiye pîvan"))
                            .foregroundStyle(MirsaPalette.textSecondary)
                            .monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(cleaning)
            .accessibilityIdentifier("settings-clean-temp")

            if let cleanupResult {
                Text(cleanupResult)
                    .font(.footnote)
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
        } footer: {
            Text(tr("Only Mirsa's own working files that are not in use. Your apps, library and projects are never touched.", "بس ملفات الشغل المؤقتة تبع مرسى اللي مو مستخدمة. تطبيقاتك ومكتبتك ومشاريعك ما بتنلمس.", ckb: "تەنها فایلە کاتییەکانی خودی میرسا کە بەکارنایەن. ئەپ و کتێبخانە و پڕۆژەکانت دەست لێ نادرێت.", kmr: "Tenê pelên xebatê yên Mirsayê yên ku nayên bikaranîn. Sepan, pirtûkxane û projeyên te nayên destlêdan."))
        }
        .task {
            await measureSizeIfNeeded()
        }
    }

    private func measureSizeIfNeeded() async {
        guard !measuring, !cleaning else { return }
        measuring = true
        let measured = await Task.detached(priority: .utility) {
            MirsaManagedTmp.measureBoundedSize()
        }.value
        measurement = measured
        measuring = false
    }

    private func cleanNow() {
        guard !cleaning else { return }
        cleaning = true
        cleanupResult = nil
        DispatchQueue.global(qos: .utility).async {
            let before = MirsaManagedTmp.measureBoundedSize()
            let removed = MirsaManagedTmp.cleanNow()
            let after = MirsaManagedTmp.measureBoundedSize()
            let freedBytes = max(0, before.bytes - after.bytes)
            let freed = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
            DispatchQueue.main.async {
                measurement = after
                cleaning = false
                if after.known && after.bytes > 0 {
                    cleanupResult = tr(
                        "Freed \(freed). Remaining files are protected, in use, or created during this session.",
                        "تم تفريغ \(freed). الملفات الباقية محمية أو قيد الاستخدام أو انعملت بهالجلسة.",
                        ckb: "\(freed) بەتاڵ کرا. فایلە ماوەکان پارێزراون یان بەکاردێن.",
                        kmr: "\(freed) hate valakirin. Pelên mayî parastî ne an di bikaranînê de ne."
                    )
                } else if removed > 0 {
                    cleanupResult = tr(
                        "Freed \(freed). Temporary files cleaned.",
                        "تم تفريغ \(freed). نضّفنا الملفات المؤقتة.",
                        ckb: "\(freed) بەتاڵ کرا. فایلە کاتییەکان پاککرانەوە.",
                        kmr: "\(freed) hate valakirin. Pelên demkî hatin paqijkirin."
                    )
                } else {
                    cleanupResult = tr(
                        "No unused temporary files to remove.",
                        "ما في ملفات مؤقتة غير مستخدمة للحذف.",
                        ckb: "هیچ فایلێکی کاتی بەکارنەهاتوو نییە بۆ سڕینەوە.",
                        kmr: "Pelên demkî yên nayên bikaranîn ji bo jêbirinê tune ne."
                    )
                }
            }
        }
    }
}
