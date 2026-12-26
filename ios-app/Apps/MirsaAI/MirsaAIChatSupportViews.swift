import SwiftUI
import UIKit

// MARK: - Native chat bubbles inside the existing مرسى AI stream
//
// Only shown when an owner approval, a proactive suggestion or a local reply is
// actually needed. The rest of the chat screen stays identical.

struct MirsaAIApprovalCardsView: View {
    @ObservedObject var controller: MirsaAIController
    let ink: Color
    let card: Color
    let rim: Color

    var body: some View {
        if !controller.pendingApprovals.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(controller.pendingApprovals) { pending in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.shield").font(.system(size: 13, weight: .semibold))
                            Text(tr5("Mirsa AI needs your approval", "مرسى AI بتحتاج موافقتك", de: "Mirsa AI braucht deine Freigabe", ckb: "Mirsa AI پێویستی بە پەسەندکردنتە", kmr: "Mirsa AI pêdivî bi pejirandina te ye"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        Text(MirsaAIApprovalNotifications.content(for: pending).body)
                            .font(.system(size: 14))
                            .foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button {
                                Task { await controller.approve(pendingID: pending.id) }
                            } label: {
                                Text(MirsaAIApprovalNotifications.approveTitle)
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MirsaPalette.tint)

                            Button {
                                controller.deny(pendingID: pending.id)
                            } label: {
                                Text(MirsaAIApprovalNotifications.denyTitle)
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                            .tint(MirsaPalette.danger)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(rim, lineWidth: 0.5))
                    .accessibilityIdentifier("mirsa-ai-approval-card")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
        }
    }
}

struct MirsaAILocalChatLinesView: View {
    @ObservedObject var controller: MirsaAIController
    let ink: Color
    let card: Color
    let rim: Color

    var body: some View {
        if !controller.chatLines.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(controller.chatLines.suffix(8)) { line in
                    if line.fromOwner {
                        HStack {
                            Spacer(minLength: 60)
                            Text(line.text)
                                .font(.system(size: 16))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(rim, lineWidth: 0.5))
                        }
                    } else {
                        Text(line.text)
                            .font(.system(size: 15))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(rim, lineWidth: 0.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 30)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Owner-only admin sheet (الإدارة / السجل)
//
// Opened only after the server confirmed `role == "owner"` AND Face ID passed
// (see MirsaAIController.verifyOwnerAccessWithBiometrics). The sheet re-checks
// `canShowAdminUI` on every render and dismisses itself the moment an admin
// call returns 401/403 (controller clears `adminSheetUnlocked`).

struct MirsaAIAuditLogSheet: View {
    @ObservedObject var controller: MirsaAIController
    @Environment(\.dismiss) private var dismiss

    @State private var tab = 0
    @State private var relayDraft = ""
    @State private var relayError: String?
    @State private var relaySaved = false
    @State private var killConfirm = false
    @State private var tokenLabel = ""
    @State private var tokenAccount = ""
    @State private var newTokenSecret: String?
    @State private var copied = false
    @State private var pingResult: MirsaRelayPingResult?
    @State private var serverPing: MirsaAIOwnerServerPing?
    @State private var pingAt: Date?
    @State private var toolName = ""
    @State private var toolOutput: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Group {
                if controller.canShowAdminUI { ownerList } else { lockedView }
            }
            .scrollContentBackground(.hidden)
            .background(MirsaPalette.sheet)
            .navigationTitle(tr5("Owner Controls", "لوحة المالك", de: "Eigentümer-Steuerung", ckb: "کۆنترۆڵی خاوەن", kmr: "Kontrola xwedan"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr5("Done", "تم", de: "Fertig", ckb: "تەواو", kmr: "Qediya")) { dismiss() }
                }
            }
        }
        .task {
            relayDraft = controller.relayURLString.isEmpty ? (controller.serverConfig?.relayUrl ?? "") : controller.relayURLString
            await controller.refreshAdminData()
        }
        .onChange(of: controller.adminSheetUnlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
        .confirmationDialog(tr5("Disable the relay for everyone?", "توقف الريلاي للكل؟", de: "Relay für alle deaktivieren?", ckb: "ڕێلای بۆ هەمووان ناچالاک بکرێت؟", kmr: "Relay ji bo giştan neçalak bibe?"),
                            isPresented: $killConfirm, titleVisibility: .visible) {
            Button(role: .destructive) {
                busy = true
                Task {
                    _ = await controller.adminKillSwitch()
                    busy = false
                }
            } label: {
                Text(tr5("Engage Kill Switch", "شغّل مفتاح الإيقاف", de: "Kill-Switch aktivieren", ckb: "کلیلی وەستاندن چالاک بکە", kmr: "Kilîta rawestandinê çalak bike"))
            }
            Button(role: .cancel) {} label: {
                Text(tr5("Cancel", "إلغاء", de: "Abbrechen", ckb: "هەڵوەشاندنەوە", kmr: "Betal bike"))
            }
        } message: {
            Text(tr5("This stops the relay globally until you enable it again.", "هذا يوقف الريلاي للكل لحين ما تعيد تشغيله.", de: "Dies stoppt das Relay global, bis du es wieder aktivierst.", ckb: "ئەمە ڕێلای بە شێوەی جیهانی دەوەستێنێت تا دووبارە چالاکی دەکەیتەوە.", kmr: "Ev relayê bi gerdûnî radiwestîne heya tu dîsa çalak bikî."))
        }
    }

    private var lockedView: some View {
        List {
            Text(tr5("Owner controls are locked until the server confirms this account as the owner.", "لوحة المالك مقفولة لحين ما يأكد السيرفر إنه هالحساب هو المالك.", de: "Die Eigentümer-Steuerung bleibt gesperrt, bis der Server dieses Konto als Eigentümer bestätigt.", ckb: "کۆنترۆڵی خاوەن قفڵە تا سێرڤەر ئەم هەژمارەی وەک خاوەن پشتڕاست دەکاتەوە.", kmr: "Kontrola xwedan girtî ye heya server vê hesabî wek xwedan piştrast bike."))
                .foregroundStyle(MirsaPalette.textSecondary)
                .listRowBackground(MirsaPalette.row)
        }
        .accessibilityIdentifier("mirsa-owner-locked")
    }

    private var ownerList: some View {
        List {
            Section {
                Picker("", selection: $tab) {
                    Text(tr5("Admin", "الإدارة", de: "Verwaltung", ckb: "ئەدمین", kmr: "Admin")).tag(0)
                    Text(tr5("Audit Log", "السجل", de: "Protokoll", ckb: "تۆمار", kmr: "Tîmar")).tag(1)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            if tab == 0 {
                adminSections
            } else {
                auditSections
            }
        }
        .accessibilityIdentifier("mirsa-owner-admin-sheet")
    }

    @ViewBuilder
    private var adminSections: some View {
        if let notice = controller.adminNotice, !notice.isEmpty {
            Section {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(MirsaPalette.danger)
                    .listRowBackground(MirsaPalette.row)
            }
        }

        Section(tr5("Server Status", "حالة السيرفر", de: "Serverstatus", ckb: "دۆخی سێرڤەر", kmr: "Rewşa serverê")) {
            statusRow(tr5("Role", "الصلاحية", de: "Rolle", ckb: "ڕۆڵ", kmr: "Rol"), controller.serverRole.rawValue)
            statusRow(tr5("Relay enabled (server)", "الريلاي مفعّل (سيرفر)", de: "Relay aktiv (Server)", ckb: "ڕێلا چالاکە (سێرڤەر)", kmr: "Relay çalak e (server)"),
                      serverFlag(controller.serverConfig?.enabled))
            statusRow(tr5("Kill switch", "مفتاح الإيقاف", de: "Kill-Switch", ckb: "کلیلی وەستاندن", kmr: "Kilîta rawestandinê"),
                      serverFlag(controller.serverConfig?.killSwitch))
            statusRow(tr5("Device", "الجهاز", de: "Gerät", ckb: "ئامێر", kmr: "Amûr"), controller.serverDeviceId.isEmpty ? "—" : controller.serverDeviceId)
        }

        Section(tr5("Relay", "الريلاي", de: "Relay", ckb: "ڕێلا", kmr: "Relay")) {
            TextField("wss://", text: $relayDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("mirsa-owner-relay-url")
            Button {
                saveRelay()
            } label: {
                Label(tr5("Validate & Save", "تحقّق واحفظ", de: "Prüfen & speichern", ckb: "پشکنین و پاشەکەوت", kmr: "Kontrol bike û tomar bike"), systemImage: "checkmark.seal")
            }
            .disabled(busy)
            .accessibilityIdentifier("mirsa-owner-relay-save")
            if let relayMessage = relayError, !relayMessage.isEmpty {
                Text(relayMessage)
                    .font(.footnote)
                    .foregroundStyle(MirsaPalette.danger)
            } else if relaySaved {
                Text(tr5("Saved to server and this device.", "انحفظ على السيرفر وعلى هالجهاز.", de: "Auf Server und diesem Gerät gespeichert.", ckb: "لە سێرڤەر و ئەم ئامێرەدا هەڵگیرا.", kmr: "Li server û vê amûrê hate tomarkirin."))
                    .font(.footnote)
                    .foregroundStyle(MirsaPalette.success)
            }
            Toggle(isOn: Binding(get: { controller.enabled }, set: { on in
                busy = true
                Task {
                    _ = await controller.setAdminEnabled(on)
                    busy = false
                }
            })) {
                Text(tr5("Connection", "الاتصال", de: "Verbindung", ckb: "پەیوەندی", kmr: "Girêdan"))
            }
            .accessibilityIdentifier("mirsa-owner-connection-toggle")
            Button(role: .destructive) {
                killConfirm = true
            } label: {
                Label(tr5("Kill Switch", "مفتاح الإيقاف", de: "Kill-Switch", ckb: "کلیلی وەستاندن", kmr: "Kilîta rawestandinê"), systemImage: "power")
            }
            .disabled(busy)
            .accessibilityIdentifier("mirsa-owner-kill-switch")
        }

        Section(tr5("Tokens", "التوكنات", de: "Tokens", ckb: "تۆکنەکان", kmr: "Token")) {
            TextField(tr5("Label (e.g. Ahmed iPhone)", "الاسم (مثلاً آيفون أحمد)", de: "Bezeichnung (z. B. Ahmeds iPhone)", ckb: "ناونیشان (بۆ نموونە ئایفۆنی ئەحمەد)", kmr: "Nav (mînak iPhone-a Ehmed)"), text: $tokenLabel)
            TextField(tr5("Account ID (optional)", "معرّف الحساب (اختياري)", de: "Konto-ID (optional)", ckb: "ناسنامەی هەژمار (ئارەزوومەندانە)", kmr: "Nasnameya hesabê (bijarte)"), text: $tokenAccount)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("mirsa-owner-token-account")
            Button {
                createToken()
            } label: {
                Label(tr5("Create token", "أنشئ توكن", de: "Token erstellen", ckb: "تۆکن دروست بکە", kmr: "Token çêke"), systemImage: "plus.circle")
            }
            .disabled(busy)
            .accessibilityIdentifier("mirsa-owner-token-create")
            if let secret = newTokenSecret {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr5("Copy this secret now — it is shown only once.", "انسخ هالسر هلق — بيظهر مرة وحدة بس.", de: "Kopiere dieses Geheimnis jetzt — es wird nur einmal angezeigt.", ckb: "ئەم نهێنییە ئێستا کۆپی بکە — تەنها جارێک نیشان دەدرێت.", kmr: "Vê nehniyê niha kopî bike — tenê carekê tê nîşandan."))
                        .font(.footnote)
                        .foregroundStyle(MirsaPalette.textSecondary)
                    Text(secret)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                        .accessibilityIdentifier("mirsa-owner-token-secret")
                    Button {
                        UIPasteboard.general.string = secret
                        copied = true
                    } label: {
                        Label(copied ? tr5("Copied", "تم النسخ", de: "Kopiert", ckb: "کۆپی کرا", kmr: "Kopî bû") : tr5("Copy", "انسخ", de: "Kopieren", ckb: "کۆپی بکە", kmr: "Kopî bike"), systemImage: "doc.on.doc")
                    }
                    .accessibilityIdentifier("mirsa-owner-token-copy")
                }
                .listRowBackground(MirsaPalette.row)
            }
            ForEach(controller.ownerTokenRows) { row in
                tokenRow(row)
            }
        }

        Section(tr5("Ping / Echo", "بينغ / إيكو", de: "Ping / Echo", ckb: "پینگ / ئێکۆ", kmr: "Ping / Eko")) {
            Button {
                runPing()
            } label: {
                Label(tr5("Run Ping", "شغّل بينغ", de: "Ping starten", ckb: "پینگ بکە", kmr: "Ping bixe"), systemImage: "waveform.path.ecg")
            }
            .disabled(busy)
            .accessibilityIdentifier("mirsa-owner-ping-run")
            if let result = pingResult {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.ok ? tr5("OK", "نجح", de: "OK", ckb: "باشە", kmr: "Baş e") : tr5("Failed", "فشل", de: "Fehlgeschlagen", ckb: "شکستخوارد", kmr: "Têkçû"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(result.ok ? MirsaPalette.success : MirsaPalette.danger)
                    if let ms = result.latencyMs {
                        Text(String(format: "RTT: %.0f ms", ms))
                            .font(.caption.monospaced())
                            .foregroundStyle(MirsaPalette.textSecondary)
                    }
                    Text(tr5("Status: ", "الحالة: ", de: "Status: ", ckb: "دۆخ: ", kmr: "Rewş: ") + result.ackStatus)
                        .font(.caption)
                        .foregroundStyle(MirsaPalette.textSecondary)
                    if let at = pingAt {
                        Text(at.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2)
                            .foregroundStyle(MirsaPalette.textTertiary)
                    }
                }
                .listRowBackground(MirsaPalette.row)
            }
            if let serverPingValue = serverPing {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr5("Server echo", "صدى السيرفر", de: "Server-Echo", ckb: "ئێکۆی سێرڤەر", kmr: "Ekoya serverê"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MirsaPalette.textPrimary)
                    Text(String(format: "RTT: %.0f ms", serverPingValue.rttMs) + " · " + serverPingValue.reply.serverTimestamp)
                        .font(.caption.monospaced())
                        .foregroundStyle(MirsaPalette.textSecondary)
                    Text(tr5("Role: ", "الصلاحية: ", de: "Rolle: ", ckb: "ڕۆڵ: ", kmr: "Rol: ") + serverPingValue.reply.role + " · " + serverPingValue.reply.service)
                        .font(.caption2)
                        .foregroundStyle(MirsaPalette.textTertiary)
                }
                .listRowBackground(MirsaPalette.row)
            }
        }

        Section(tr5("Tools", "الأدوات", de: "Tools", ckb: "ئامرازەکان", kmr: "Amûr")) {
            TextField("echo / time / list_tools", text: $toolName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("mirsa-owner-tool-name")
            Button {
                runTool()
            } label: {
                Label(tr5("Execute tool", "شغّل الأداة", de: "Tool ausführen", ckb: "ئامراز جێبەجێ بکە", kmr: "Amûrê bixebitîne"), systemImage: "wrench.and.screwdriver")
            }
            .disabled(busy || toolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("mirsa-owner-tool-run")
            if let toolOutputValue = toolOutput, !toolOutputValue.isEmpty {
                Text(toolOutputValue)
                    .font(.caption.monospaced())
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    @ViewBuilder
    private var auditSections: some View {
        if !controller.serverAuditEntries.isEmpty {
            Section(tr5("Server audit", "سجل السيرفر", de: "Server-Protokoll", ckb: "تۆماری سێرڤەر", kmr: "Tîmara serverê")) {
                ForEach(controller.serverAuditEntries) { entry in
                    serverAuditRow(entry)
                }
            }
        }
        Section(tr5("On this device", "على هذا الجهاز", de: "Auf diesem Gerät", ckb: "لەسەر ئەم ئامێرە", kmr: "Li vê amûrê")) {
            if controller.auditLog.isEmpty {
                Text(tr5("No activity yet.", "ما في نشاط لسا.", de: "Noch keine Aktivität.", ckb: "هێشتا هیچ چالاکییەک نییە.", kmr: "Hê çu çalakî tune."))
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .listRowBackground(MirsaPalette.row)
            }
            ForEach(controller.auditLog) { entry in
                localAuditRow(entry)
            }
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(MirsaPalette.textPrimary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(MirsaPalette.textSecondary)
                .environment(\.layoutDirection, .leftToRight)
        }
        .listRowBackground(MirsaPalette.row)
    }

    private func serverFlag(_ flag: Bool?) -> String {
        guard let flag else { return "—" }
        return flag ? tr5("On", "مفعّل", de: "Ein", ckb: "چالاک", kmr: "Çalak") : tr5("Off", "موقّف", de: "Aus", ckb: "ناچالاک", kmr: "Neçalak")
    }

    private func tokenRow(_ row: MirsaAIOwnerTokenRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.label.isEmpty ? "—" : row.label)
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text(row.active ? tr5("Active", "فعّال", de: "Aktiv", ckb: "چالاک", kmr: "Çalak") : tr5("Revoked", "ملغى", de: "Widerrufen", ckb: "هەڵوەشاوە", kmr: "Betalkirî"))
                    .font(MirsaFont.badge)
                    .foregroundStyle(row.active ? MirsaPalette.success : MirsaPalette.danger)
            }
            if !row.accountId.isEmpty {
                Text(tr5("Account: ", "الحساب: ", de: "Konto: ", ckb: "هەژمار: ", kmr: "Hesab: ") + row.accountId)
                    .font(.caption.monospaced())
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            if !row.deviceId.isEmpty {
                Text(tr5("Device: ", "الجهاز: ", de: "Gerät: ", ckb: "ئامێر: ", kmr: "Amûr: ") + row.deviceId)
                    .font(.caption.monospaced())
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            if row.active {
                Button(role: .destructive) {
                    revoke(row)
                } label: {
                    Text(tr5("Revoke", "الغِ التوكن", de: "Widerrufen", ckb: "هەڵوەشاندنەوە", kmr: "Betalke"))
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            }
        }
        .listRowBackground(MirsaPalette.row)
    }

    private func serverAuditRow(_ entry: MirsaAIServerAuditEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.action)
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text("\(entry.status)")
                    .font(MirsaFont.badge)
                    .foregroundStyle(resultColor(entry.result))
            }
            Text(entry.method + " " + entry.route)
                .font(.caption.monospaced())
                .foregroundStyle(MirsaPalette.textSecondary)
                .environment(\.layoutDirection, .leftToRight)
            if !entry.accountId.isEmpty {
                Text(tr5("Caller: ", "المستدعي: ", de: "Aufrufer: ", ckb: "داواکار: ", kmr: "Bangkir: ") + entry.accountId)
                    .font(.caption2)
                    .foregroundStyle(MirsaPalette.textTertiary)
            }
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
            Text(entry.timestamp)
                .font(.caption2)
                .foregroundStyle(MirsaPalette.textTertiary)
        }
        .listRowBackground(MirsaPalette.row)
    }

    private func localAuditRow(_ entry: MirsaMCPAuditRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.memberName.isEmpty ? "—" : entry.memberName)
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text(entry.result.title)
                    .font(MirsaFont.badge)
                    .foregroundStyle(color(for: entry.result))
            }
            Text(entry.tool)
                .font(.caption.monospaced())
                .foregroundStyle(MirsaPalette.textSecondary)
            Text(entry.summary)
                .font(.footnote)
                .foregroundStyle(MirsaPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2)
                .foregroundStyle(MirsaPalette.textTertiary)
        }
        .listRowBackground(MirsaPalette.row)
    }

    private func resultColor(_ result: String) -> Color {
        switch result.lowercased() {
        case "allowed", "succeeded": return MirsaPalette.success
        case "denied", "error", "failed", "timed_out": return MirsaPalette.danger
        default: return MirsaPalette.warning
        }
    }

    private func saveRelay() {
        busy = true
        Task {
            let error = await controller.setRelayURL(relayDraft)
            relayError = error
            relaySaved = error == nil
            busy = false
        }
    }

    private func createToken() {
        busy = true
        Task {
            let created = await controller.createAdminToken(label: tokenLabel, accountId: tokenAccount)
            if let created {
                newTokenSecret = created.secret
                copied = false
                tokenLabel = ""
                tokenAccount = ""
            }
            busy = false
        }
    }

    private func revoke(_ row: MirsaAIOwnerTokenRow) {
        busy = true
        Task {
            if row.isServerBacked {
                _ = await controller.revokeServerToken(id: row.id)
            } else if let memberID = row.localMemberID {
                _ = await controller.revokeMemberWithBiometrics(id: memberID)
            }
            busy = false
        }
    }

    private func runPing() {
        busy = true
        Task {
            let relay = await controller.runRelayPingTest()
            let server = await controller.runOwnerServerPing()
            pingResult = relay
            serverPing = server
            pingAt = Date()
            busy = false
        }
    }

    private func runTool() {
        busy = true
        Task {
            toolOutput = await controller.runOwnerAdminTool(name: toolName)
            busy = false
        }
    }

    private func color(for result: MirsaMCPAuditResult) -> Color {
        switch result {
        case .succeeded: return MirsaPalette.success
        case .denied, .revokedToken, .disabled, .failed, .timedOut: return MirsaPalette.danger
        default: return MirsaPalette.warning
        }
    }
}
