import SwiftUI

/// Candidate design for the space under the build card (`-FSInfoDesign`).
struct BuildInfoThree: View {
    let info: BuildInfo
    let tint: Color
    /// Opens a tweak's detail sheet.
    let open: (TweakInfo) -> Void

    /// True when this design shows the pre-flight warning itself (the dock then leaves it out).
    static let showsAttention = false

    var body: some View {
        Text("Not built yet").foregroundStyle(.secondary)
    }
}
