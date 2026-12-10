import SwiftUI

/// Read-only planning over the active developer session. No local quota ledger.
struct AppIDSlotPlannerView: View {
    @ObservedObject var store: AppsStore
    @State private var requested = ""
    @State private var refreshing = false
    @State private var refreshFailed = false
    private var snapshot: AppIDSlotPlan? { store.account?.appIDSlotPlan }
    private var arabic: Bool { L.lang == .arabic || L.lang == .sorani }

    var body: some View {
        ZStack {
            AuroraBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(personalText("Your week, without surprises", "أسبوعك، بدون مفاجآت"), systemImage: "calendar.badge.clock")
                        .font(MirsaFont.sheetTitle)
                    if let account = store.account {
                        Text(account.teamName.isEmpty ? account.teamID : account.teamName)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityLabel(personalText("Developer team ", "فريق المطوّر ") + account.teamID)
                    }
                    if let plan = snapshot {
                        quota(plan)
                        if plan.nearLimit {
                            Label(personalText("You're close to the limit. Reuse registered IDs before creating new ones.", "اقتربت من الحد. أعد استخدام المعرّفات المسجّلة قبل إنشاء غيرها."), systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline).foregroundStyle(.orange)
                        }
                        projection(plan)
                        expirations(plan)
                        registry(plan)
                        Text(personalText("Last checked ", "آخر تحقق ") + plan.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(personalText("Sign in with your Apple ID and refresh to read your real quota. Imported certificates do not provide weekly usage.", "سجّل الدخول بحساب Apple وحدّث لقراءة حصتك الفعلية. الشهادات المستوردة ما بتعطي استهلاك الأسبوع."))
                            .foregroundStyle(.secondary)
                    }
                    if refreshFailed {
                        Label(personalText("Couldn't update. Any figures above are from the last check, not a live balance.", "تعذّر التحديث. الأرقام بالأعلى من آخر تحقق، وليست رصيداً مباشراً."), systemImage: "wifi.exclamationmark")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Button { Task { await refresh() } } label: {
                        HStack {
                            if refreshing { ProgressView() }
                            Label(personalText("Check with Apple", "تحقق من Apple"), systemImage: "arrow.clockwise")
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.mirsaPrimary).disabled(refreshing || store.account == nil)
                    Text(personalText("This is a plan, not a reservation. Extensions may need additional IDs. The signer checks Apple's current balance and reuses exact registered bundle IDs before creating any new ones. Deleting an ID does not guarantee a weekly slot is freed. Expiration dates are not guaranteed quota-reset dates.", "هذه خطة وليست حجزاً. الإضافات قد تحتاج معرّفات إضافية. التوقيع يتحقق من رصيد Apple الحالي ويعيد استخدام معرّفات الحزم المسجّلة المطابقة قبل إنشاء غيرها. حذف معرّف لا يضمن تحرير خانة أسبوعية، وتواريخ الانتهاء ليست مواعيد مؤكدة لتجدد الحصة."))
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }
        }
        .navigationTitle(personalText("App ID weekly planner", "مخطط معرّفات الأسبوع"))
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, arabic ? .rightToLeft : .leftToRight)
        .accessibilityIdentifier("app-id-slot-planner")
    }

    private func quota(_ plan: AppIDSlotPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(personalText("Weekly App IDs", "معرّفات التطبيقات الأسبوعية")).font(.headline)
            if let available = plan.available, let maximum = plan.maximum, let used = plan.used {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(available.formatted()).font(.system(size: 52, weight: .light, design: .rounded)).monospacedDigit()
                    Text(personalText("left of ", "متبقية من ") + maximum.formatted()).foregroundStyle(.secondary)
                }
                ProgressView(value: Double(used), total: Double(maximum)).tint(plan.nearLimit ? .orange : .mint)
                    .accessibilityLabel(personalText("Used", "المستخدم"))
                    .accessibilityValue("\(used) / \(maximum)")
                Text(personalText("Used ", "المستخدم ") + used.formatted()).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(personalText("Apple didn't return a valid quota. Usage is unknown.", "لم تُرجع Apple حصة صالحة. الاستهلاك غير معروف."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20).appsGlass(cornerRadius: 26, tint: .mint)
    }

    private func projection(_ plan: AppIDSlotPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Plan your next apps", "خطّط لتطبيقاتك القادمة"), systemImage: "square.stack.3d.up").font(.headline)
            Text(personalText("Enter final signing bundle IDs, including extensions, one per line. Exact matches can be reused.", "أدخل معرّفات الحزم النهائية للتوقيع، بما فيها الإضافات، كل معرّف بسطر. المطابقات التامة يمكن إعادة استخدامها."))
                .font(.footnote).foregroundStyle(.secondary)
            TextField("com.example.app", text: $requested, axis: .vertical)
                .lineLimit(2...6).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(.body, design: .monospaced)).padding(12)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityLabel(personalText("Planned bundle IDs", "معرّفات الحزم المخطط لها"))
            if !requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let result = plan.project(requested.components(separatedBy: .whitespacesAndNewlines)) {
                    Text(personalText("Reusable ", "قابلة لإعادة الاستخدام ") + result.reused.count.formatted()
                         + " · " + personalText("New ", "جديدة ") + result.new.count.formatted()).font(.subheadline.weight(.semibold))
                    if let remaining = result.remaining {
                        Label(result.exceedsLimit
                              ? personalText("This plan exceeds the reported quota.", "الخطة تتجاوز الحصة المُبلّغ عنها.")
                              : personalText("Expected remaining ", "المتبقي المتوقع ") + remaining.formatted(),
                              systemImage: result.exceedsLimit ? "exclamationmark.triangle.fill" : "checkmark.circle")
                            .font(.footnote).foregroundStyle(result.exceedsLimit ? Color.orange : Color.mint)
                    } else {
                        Text(personalText("Remaining quota is unknown.", "الحصة المتبقية غير معروفة.")).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text(personalText("Registered IDs weren't returned. Reuse and required slots are unknown.", "لم تصل قائمة المعرّفات. إعادة الاستخدام والخانات المطلوبة غير معروفة."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.padding(20).appsGlass(cornerRadius: 26)
    }

    private func expirations(_ plan: AppIDSlotPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Next 7 days", "الأيام السبعة القادمة"), systemImage: "calendar").font(.headline)
            Text(personalText("Reported ID expirations only, not promised slot releases.", "انتهاء المعرّفات حسب البيانات فقط، وليس وعداً بتحرير الخانات."))
                .font(.footnote).foregroundStyle(.secondary)
            let start = Calendar.current.startOfDay(for: Date())
            ForEach(0..<7, id: \.self) { offset in
                if let day = Calendar.current.date(byAdding: .day, value: offset, to: start),
                   let end = Calendar.current.date(byAdding: .day, value: 1, to: day) {
                    let ids = plan.expiring(in: DateInterval(start: day, end: end))
                    HStack {
                        Text(day, format: .dateTime.weekday(.wide).day().month(.abbreviated))
                        Spacer()
                        Text(ids.isEmpty ? "⋯" : ids.count.formatted())
                            .monospacedDigit().foregroundStyle(ids.isEmpty ? Color.secondary : Color.mint)
                    }.font(.subheadline)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(day.formatted(date: .abbreviated, time: .omitted) + " " + (ids.isEmpty
                            ? personalText("No reported expirations", "لا يوجد انتهاء مُبلّغ عنه")
                            : personalText("Reported expirations ", "انتهاء مُبلّغ عنه ") + ids.count.formatted()))
                }
            }
        }.padding(20).appsGlass(cornerRadius: 26)
    }

    private func registry(_ plan: AppIDSlotPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(personalText("Registered with Apple", "المسجّلة لدى Apple"), systemImage: "number.square").font(.headline)
            if plan.registered.isEmpty {
                Text(plan.inventoryKnown ? personalText("No registered IDs were returned.", "لم يصل أي معرّف مسجّل.")
                     : personalText("Registered IDs are unknown.", "المعرّفات المسجّلة غير معروفة."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(plan.registered) { item in
                VStack(alignment: .leading, spacing: 4) {
                    if !item.name.isEmpty { Text(item.name).font(.subheadline.weight(.medium)) }
                    Text(item.identifier).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                    Text(item.expires.map { personalText("Expires ", "ينتهي ") + $0.formatted(date: .abbreviated, time: .shortened) }
                         ?? personalText("Expiration not provided", "تاريخ الانتهاء غير متوفر"))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if item.id != plan.registered.last?.id { Divider() }
            }
        }.padding(20).appsGlass(cornerRadius: 26)
    }

    @MainActor private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        refreshFailed = !(await store.refreshAppIDPlan())
        refreshing = false
    }
}
