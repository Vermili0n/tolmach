import SwiftUI

/// Two ways to use the app; only one of them holds the microphone at a time.
struct RootView: View {
    @StateObject private var solo = Pipeline()
    @StateObject private var duo = DuoPipeline()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            SoloView(pipeline: solo)
                .tabItem { Label("Один телефон", systemImage: "ear") }
                .tag(0)
            DuoView(duo: duo)
                .tabItem { Label("Вдвоём", systemImage: "qrcode") }
                .tag(1)
        }
        .onChange(of: tab) { _, selected in
            if selected == 0 {
                duo.leave()
            } else {
                solo.stop()
            }
        }
        .onOpenURL { url in
            // A code scanned with the system camera opens the app with its link.
            guard DuoPipeline.code(from: url.absoluteString) != nil else { return }
            solo.stop()
            duo.leave()
            tab = 1
            duo.join(code: url.absoluteString)
        }
    }
}
