import Foundation

/// Just enough of the app page for ConfigureChoices, without SwiftUI.
struct AppPageContext {
    let group: AppGroup
    let build: CatalogueBuild
}

extension ConfigureChoices.VersionRow {
    /// Everything a row says under its version, in the order the picker shows it.
    var secondaryLine: String {
        ([tweakVersion] + marks + [source, age]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
