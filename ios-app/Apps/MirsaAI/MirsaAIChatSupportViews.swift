import SwiftUI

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

// MARK: - Quiet corner Audit Log sheet (السجل)

struct MirsaAIAuditLogSheet: View {
    @ObservedObject var controller: MirsaAIController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if controller.auditLog.isEmpty {
                    Text(tr5("No activity yet.", "ما في نشاط لسا.", de: "Noch keine Aktivität.", ckb: "هێشتا هیچ چالاکییەک نییە.", kmr: "Hê çu çalakî tune."))
                        .foregroundStyle(MirsaPalette.textSecondary)
                        .listRowBackground(MirsaPalette.row)
                }
                ForEach(controller.auditLog) { entry in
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
            }
            .scrollContentBackground(.hidden)
            .background(MirsaPalette.sheet)
            .navigationTitle(tr5("Audit Log", "السجل", de: "Protokoll", ckb: "تۆمار", kmr: "Tîmar"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr5("Done", "تم", de: "Fertig", ckb: "تەواو", kmr: "Qediya")) { dismiss() }
                }
            }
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
