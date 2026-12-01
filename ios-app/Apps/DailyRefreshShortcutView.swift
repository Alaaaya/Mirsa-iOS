import SwiftUI
import UIKit

/// Daily-refresh shortcut guide (Settings → Daily refresh).
/// The shortcut itself is built once in the Shortcuts app from the recipe
/// below: a .shortcut file cannot be delivered from inside Mirsa, because
/// shortcut files are signed by Apple since iOS 15 and a hand-built file is
/// rejected on import. The recipe follows SideStore's proven order (Set VPN
/// twice with a wait, refresh step last) with the VPN-off step added after
/// a 30-second wait, as requested.
struct DailyRefreshShortcutSheet: View {
    @EnvironmentObject var vm: AppViewModel
    @ObservedObject var store: AppsStore
    @Environment(\.dismiss) private var dismiss
    @State private var resultText: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(tr("Renews all your apps every day at 3 AM through Shortcuts, without opening Mirsa. You build it once from the recipe below, then it runs on its own.", "بيجدّد كل تطبيقاتك كل يوم 3 الصبح من تطبيق Shortcuts، بلا ما تفتح مرسى. بتبنيه مرة وحدة من الوصفة يلي تحت، وبعدين بيشتغل لحالو."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Group {
                        Text(tr("The shortcut", "الشورتكت")).font(.headline)
                        step(1, tr("Set VPN → Connect → LocalDevVPN", "Set VPN ← Connect ← LocalDevVPN"))
                        step(2, tr("Wait → 3 seconds", "Wait ← 3 ثواني"))
                        step(3, tr("Set VPN → Connect → LocalDevVPN (again — Set VPN returns as soon as iOS starts connecting, not when the tunnel is up)", "Set VPN ← Connect ← LocalDevVPN (مرة تانية — Set VPN بيخلص أول ما iOS يبلش يتصل، مو لما النفق يجهز)"))
                        step(4, tr("Wait → 3 seconds", "Wait ← 3 ثواني"))
                        step(5, tr("Mirsa → “Renew All Apps” (turn “Show When Run” off)", "Mirsa ← “جدد كل التطبيقات” (طفي “Show When Run”)"))
                        step(6, tr("Wait → 30 seconds (let the renewal finish before the VPN goes down)", "Wait ← 30 ثانية (خلي التجديد يخلص قبل ما يطفي الـVPN)"))
                        step(7, tr("Set VPN → Disconnect → LocalDevVPN", "Set VPN ← Disconnect ← LocalDevVPN"))
                        Text(tr("If a renewal ever gets cut off, remove steps 6–7 and leave the VPN on — the renewal is what matters.", "إذا شي مرة انقطع التجديد، شيل الخطوتين 6 و7 وخلي الـVPN شغال — التجديد هو المهم."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Group {
                        Text(tr("Daily automation", "الأتمتة اليومية")).font(.headline)
                        step(1, tr("Shortcuts → Automation → + → Time of Day → 3:00 AM → Daily → Run Immediately", "Shortcuts ← Automation ← + ← Time of Day ← 3:00 صباحاً ← Daily ← Run Immediately"))
                        step(2, tr("Pick the shortcut you just built, then Done.", "اختار الشورتكت يلي بنيتو، بعدين Done."))
                        Text(tr("Keep the phone on Wi-Fi and charging at night, and Background App Refresh on for Mirsa and Shortcuts. Run the shortcut once by hand first and allow any permission prompts, or the automation cannot run unattended.", "خلي التلفون على الواي فاي وعم يشحن بالليل، وBackground App Refresh شغال لمرسى ولـShortcuts. شغّل الشورتكت مرة بإيدك أول شي ووافق على أي طلب إذن، وإلا الأتمتة ما بتشتغل لحالها."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Group {
                        Button(tr("Open Shortcuts app", "افتح تطبيق Shortcuts")) {
                            if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(copied ? tr("Copied", "اننسخ") : tr("Copy the steps", "انسخ الخطوات")) {
                            UIPasteboard.general.string = recipeText
                            copied = true
                        }
                        .buttonStyle(.bordered)
                        Button(tr("Try renewing now", "جرّب التجديد هلق")) {
                            Task {
                                vm.refreshNetworkStatus()
                                guard vm.vpnUp else {
                                    resultText = tr("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من صحة ملف الاقتران.")
                                    return
                                }
                                let report = await store.refreshAllDetailed(vm: vm, withinDays: nil)
                                if report.attempted == 0 {
                                    resultText = tr("No installed apps to renew.", "ما في تطبيقات مثبّتة للتجديد.")
                                } else {
                                    var lines = [L.f("refresh.report.ok", report.renewed.count, report.attempted)]
                                    for f in report.failed { lines.append("• \(f.name): \(f.reason)") }
                                    resultText = lines.joined(separator: "\n")
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    if let resultText {
                        Text(resultText)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(MirsaPalette.row, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }
            .navigationTitle(tr("Daily refresh shortcut", "شورتكت التجديد اليومي"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L.t("settings.done")) { dismiss() } } }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(.tint, in: Circle())
                .foregroundStyle(.white)
            Text(text).font(.subheadline)
        }
    }

    private var recipeText: String {
        """
        \(tr("Daily refresh — Mirsa", "التجديد اليومي — مرسى"))
        1. Set VPN → Connect → LocalDevVPN
        2. Wait → 3 seconds
        3. Set VPN → Connect → LocalDevVPN
        4. Wait → 3 seconds
        5. Mirsa → Renew All Apps
        6. Wait → 30 seconds
        7. Set VPN → Disconnect → LocalDevVPN

        \(tr("Automation: Shortcuts → Automation → Time of Day → 3:00 AM → Daily → Run Immediately", "الأتمتة: Shortcuts ← Automation ← Time of Day ← 3:00 صباحاً ← Daily ← Run Immediately"))
        """
    }
}
