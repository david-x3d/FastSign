import Foundation

/// What ConfigureChoices reads of the app page's context, which otherwise belongs to SwiftUI.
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
