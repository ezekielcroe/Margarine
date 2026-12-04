import SwiftUI
import SwiftData

@main
struct MargarineApp: App {
    @State private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(settings)
                .preferredColorScheme(settings.effectiveScheme)
        }
        .modelContainer(for: [LibraryFolder.self, DocumentState.self, Annotation.self])
    }
}
