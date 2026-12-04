import SwiftUI

@main
struct MirsaSetupApp: App {
    var body: some Scene {
        WindowGroup {
            SetupView().preferredColorScheme(.dark)
        }
    }
}
