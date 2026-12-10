import SwiftUI

@main struct AddonRowsFixtureApp: App {
    var body: some Scene { WindowGroup { FixtureRoot().environment(\.layoutDirection, .rightToLeft).preferredColorScheme(.dark) } }
}

struct FixtureRoot: View {
    @State private var explain = true
    @State private var method = "direct"
    var options: [AddonMethodOption] {
        [("direct", "مباشر (أمر تحميل في Mach-O)", "link"), ("load_control", "LoadControl (داخل التطبيق)", "square.stack.3d.up"),
         ("shared_library", "مكتبة مشتركة", "books.vertical"), ("separate_extension", "امتداد منفصل", "puzzlepiece.extension")]
            .map { AddonMethodOption(id: $0.0, title: $0.1, icon: $0.2, selected: $0.0 == method) }
    }
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.04, blue: 0.05), Color(red: 0.09, green: 0.08, blue: 0.06)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 12) {
                AddonsSectionHeader(title: "الإضافات المحقونة", importLabel: "استيراد", deleteAllLabel: "حذف الكل",
                                    onImport: {}, onDeleteAll: {}, addControl: { Label("إضافة", systemImage: "plus") },
                                    exportControl: AnyView(Button {} label: { Image(systemName: "square.and.arrow.up") }), exportLabel: "تصدير")
                if explain { AddonExplainer(text: "اضغط على السطر الثاني لتغيير طريقة الحقن أو الهدف أو الترتيب.") { explain = false } }
                ForEach(Array(["SampleFilter.dylib", "SampleTools.dylib", "SampleKit.framework"].enumerated()), id: \.offset) { i, name in
                    AddonRow(title: name, subtitle: method == "direct" ? "مباشر" : (options.first { $0.selected }?.title ?? ""), removeLabel: "حذف", onRemove: {}, startOpen: ProcessInfo.processInfo.arguments.contains("-popover") && i == 0) {
                        AddonMethodList(options: options) { method = $0.id }
                        AddonPopoverDivider()
                        AddonPopoverAction(title: "الهدف: التطبيق الرئيسي", icon: "scope") {}
                        AddonPopoverAction(title: "استبدال إضافة أصلية…", icon: "arrow.triangle.2.circlepath") {}
                        AddonPopoverAction(title: "تحريك للأعلى", icon: "arrow.up") {}
                        AddonPopoverAction(title: "تحريك للأسفل", icon: "arrow.down") {}
                        AddonPopoverAction(title: "مشاركة", icon: "square.and.arrow.up") {}
                    }
                }
                Spacer()
            }.padding(16)
        }
    }
}
