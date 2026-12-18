import SwiftUI

/// Patch #66 — signing settings sheet, opened from the gear button on the
/// Projects page header. Compression level, install/delete after signing,
/// the output-filename template (with a live preview), and a link to the
/// Storage page (#59). Arabic + the five app languages, LTR, Mirsa purple.
struct MirsaSigningSettingsView: View {
    @AppStorage(MirsaSigningSettings.compressionLevelKey) private var compressionRaw = MirsaCompressionLevel.fast.rawValue
    @AppStorage(MirsaSigningSettings.installAfterSigningKey) private var installAfterSigning = false
    @AppStorage(MirsaSigningSettings.deleteAfterInstallKey) private var deleteAfterInstall = false
    @AppStorage(MirsaSigningSettings.filenameTemplateKey) private var template = MirsaSigningSettings.defaultFilenameTemplate

    @AppStorage(InjectionDefaults.methodKey) private var injectionMethod = InjectionMethod.direct.rawValue

    private var level: MirsaCompressionLevel {
        MirsaCompressionLevel(rawValue: compressionRaw) ?? .fast
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(tr("Compression level", "مستوى الضغط"), selection: $compressionRaw) {
                        ForEach(MirsaCompressionLevel.allCases, id: \.self) { level in
                            Text(level.title).tag(level.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(level.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(tr("Compression level", "مستوى الضغط"))
                } footer: {
                    Text(tr("Fast is the default: it packs the IPA quickest. Maximum squeezes the smallest file but is the slowest.",
                            "السريع هو الافتراضي: بيعبّي الـ IPA بأسرع وقت. الحد الأقصى بيعطي أصغر ملف بس هو الأبطأ."))
                }

                Section {
                    Picker(tr("Default injection style", "طريقة الحقن الافتراضية"), selection: $injectionMethod) {
                        ForEach(InjectionMethod.allCases, id: \.self) { method in
                            Text(method.title).tag(method.rawValue)
                        }
                    }
                    .accessibilityIdentifier("signing-default-injection-style")
                } header: {
                    Text(tr("Injection", "الحقن"))
                } footer: {
                    Text(tr("Applies to add-ons that follow the global setting. Explicit add-on choices stay unchanged. Shared libraries and extensions still require valid targets in each project.",
                            "بينطبق على الإضافات يلي بتتبع الإعداد العام. الخيارات الخاصة بكل إضافة بتضل متل ما هي. المكتبات المشتركة والامتدادات بتحتاج أهداف صالحة بكل مشروع."))
                }

                Section {
                    Toggle(isOn: $installAfterSigning) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("Install after signing", "التثبيت بعد التوقيع"))
                            Text(tr("Goes straight to installing, without the confirmation prompt.", "بيروح للتثبيت مباشرة، بلا تنبيه للتأكيد."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: $deleteAfterInstall) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("Delete automatically after install", "الحذف تلقائيًا بعد التثبيت"))
                            Text(tr("Removes the signed IPA once it has been handed off to iOS.", "بيمسح الـ IPA الموقّع بعد ما يتحوّل لنظام iOS."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!installAfterSigning)
                } header: {
                    Text(tr("After signing", "بعد التوقيع"))
                }

                Section {
                    TextField(MirsaSigningSettings.defaultFilenameTemplate, text: $template)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.body.monospaced())
                    HStack(spacing: 6) {
                        Text(tr("Preview:", "المعاينة:"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(MirsaSigningSettings.previewFilename(template: template) + ".ipa")
                            .font(.footnote.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Button(tr("Reset to default", "إعادة للافتراضي")) {
                        template = MirsaSigningSettings.defaultFilenameTemplate
                    }
                    .disabled(template == MirsaSigningSettings.defaultFilenameTemplate)
                } header: {
                    Text(tr("Output filename", "اسم ملف الإخراج"))
                } footer: {
                    Text(tr("Variables: [name] [displayName] [bundleId] [version] [timestamp] {yyyyMMdd} {HHmm}",
                            "المتغيرات: [name] [displayName] [bundleId] [version] [timestamp] {yyyyMMdd} {HHmm}"))
                }

                Section {
                    NavigationLink {
                        PortableBackup43NativeView()
                    } label: {
                        Label(tr("Portable backup", "النسخ القابلة للنقل"), systemImage: "externaldrive")
                    }
                    NavigationLink {
                        MirsaStorageView()
                    } label: {
                        Label(tr("Storage", "التخزين"), systemImage: "internaldrive")
                    }
                }
            }
            .navigationTitle(tr("Signing settings", "إعدادات التوقيع"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
