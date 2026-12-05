import SwiftUI
import SwiftData

@main
struct MargarineApp: App {
    @State private var settings = SettingsStore()
    @State private var router = DeepLinkRouter()
    @State private var splashVisible = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                LibraryView()
                    .environment(settings)
                    .environment(router)
                    .onOpenURL { router.handle($0) }
                    .preferredColorScheme(settings.effectiveScheme)
                if splashVisible {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .task {
                // The launch screen hands over to this identical view, which fades once the Library is
                // drawn underneath: long enough to read the name, short enough not to hold anyone up.
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeOut(duration: 0.3)) { splashVisible = false }
            }
        }
        .modelContainer(for: [LibraryFolder.self, DocumentState.self, Annotation.self])
    }
}

/// The logo and name on the logo's cream: the same image and colour as the launch screen
/// (Margarine-Info.plist), at the same size and place, so the hand-over can't be seen.
private struct SplashView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground")
            Image("LaunchLogo")
        }
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel("Margarine")
    }
}
