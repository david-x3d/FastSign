import SwiftUI

@main
struct FastSignApp: App {
    @State private var model: AppModel

    init() {
        Mono.registerFonts()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(model.prefs.appearance.scheme)
                .tint(.primary)
                .onOpenURL { url in model.handle(url: url) }
        }
    }
}
