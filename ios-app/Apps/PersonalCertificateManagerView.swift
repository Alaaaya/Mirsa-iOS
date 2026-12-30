import SwiftUI

struct PersonalCertificateManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var identities: [PersonalIdentityVault.SavedIdentity] = []
    @State private var selectedID: String?
    @State private var adding = false
    @State private var removing: PersonalIdentityVault.SavedIdentity?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground().ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(personalText("Signing certificates", "شهادات التوقيع")).font(MirsaFont.sheetTitle)
                        Text(personalText("The selected certificate is used for signing. Dates come from the files on this device; they do not prove the certificate is valid or unrevoked.",
                                          "الشهادة المحددة هي اللي بتوقّع. التواريخ من الملفات على جهازك، وما بتثبت إنو الشهادة صالحة أو مو ملغاة."))
                            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if identities.isEmpty {
                            Text(personalText("No saved certificates yet.", "ما في شهادات محفوظة."))
                                .font(.footnote)
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                        ForEach(identities) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Button { choose(item) } label: {
                                    HStack(alignment: .top, spacing: 12) {
                                        Image(systemName: item.id == selectedID ? "checkmark.circle.fill" : "circle")
                                            .font(.title3).foregroundStyle(item.id == selectedID ? Color.green : MirsaPalette.textTertiary)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name).font(.headline).lineLimit(2)
                                            Text(tr("Team ID: ", "معرّف الفريق: ") + MirsaBidi.isolateLTR(item.teamID))
                                                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                            Text(MirsaBidi.isolateLTR(item.bundleID))
                                                .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                                .mirsaLTRIdentifier()
                                            if !item.profileType.isEmpty { Text(item.profileType).font(.caption2).foregroundStyle(MirsaPalette.textSecondary) }
                                            if let e = item.expiry {
                                                Text(personalText("Local expiry date: ", "تاريخ الانتهاء المحلي: ") + e.formatted(date: .abbreviated, time: .omitted))
                                                    .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }.buttonStyle(.mirsaPress)
                                NavigationLink { PersonalCertificateDetailsView(identity: item) } label: { Image(systemName: "info.circle") }
                                Button(role: .destructive) { removing = item } label: { Image(systemName: "trash") }
                            }.padding(16).appsGlass(cornerRadius: 22)
                        }
                        Button { adding = true } label: {
                            Label(personalText("Add certificate", "إضافة شهادة"), systemImage: "plus.circle.fill").fontWeight(.semibold)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                        }.buttonStyle(.mirsaPrimary)
                        if let message { Text(message).font(.footnote) }
                    }.padding(20)
                }
            }
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button(personalText("Back", "رجوع")) { dismiss() } } }
        }
        .presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
        .preferredColorScheme(MirsaPalette.scheme).environment(\.layoutDirection, .leftToRight)
        .sheet(isPresented: $adding, onDismiss: reload) {
            NavigationStack {
                ScrollView { PersonalCertificateView(onSaved: reload).padding(20) }
                    .background(AuroraBackground().ignoresSafeArea(edges: .bottom))
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button(personalText("Back", "رجوع")) { adding = false } } }
            }
            .presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
            .preferredColorScheme(MirsaPalette.scheme).environment(\.layoutDirection, .leftToRight)
        }
        .confirmationDialog(personalText("Delete this certificate?", "حذف هالشهادة؟"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { item in
            Button(personalText("Delete", "حذف"), role: .destructive) {
                do { try PersonalIdentityVault.remove(item.id) } catch { message = error.localizedDescription }
                removing = nil; reload()
            }
        } message: { item in
            Text(item.name + "\n" + personalText("Its P12 and profile are removed from this device. Apps already signed are not affected.", "الـP12 والبروفايل بينحذفوا من الجهاز. التطبيقات الموقّعة قبل ما بتتأثر."))
        }
        .task { reload() }
        // Patch #69 — a P12 / mobileprovision shared to Mirsa opens the add
        // form, where PersonalCertificateView pre-fills it.
        .onReceive(NotificationCenter.default.publisher(for: .mirsaIncomingCertificate)) { _ in adding = true }
    }
    private func reload() {
        Task {
            do {
                let (all, id) = try await PersonalIdentityVault.offMain {
                    (try PersonalIdentityVault.savedIdentities(), try PersonalIdentityVault.selectedID())
                }
                identities = all
                selectedID = id
            } catch { message = error.localizedDescription }
        }
    }
    private func choose(_ item: PersonalIdentityVault.SavedIdentity) {
        do { try PersonalIdentityVault.select(item.id); selectedID = item.id }
        catch { message = error.localizedDescription }
    }
}
