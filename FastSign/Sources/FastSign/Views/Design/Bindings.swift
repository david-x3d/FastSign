import SwiftUI

extension Binding where Value == Bool {
    /// true as long as there's a value, and false throws it away. For alerts.
    @MainActor
    init<Wrapped>(isPresent optional: Binding<Wrapped?>) {
        self.init(get: { optional.wrappedValue != nil }, set: { if !$0 { optional.wrappedValue = nil } })
    }
}
