import SwiftUI

extension Binding where Value == Bool {
    /// True while `optional` holds a value; setting it false clears the value. For alerts driven by an optional.
    @MainActor
    init<Wrapped>(isPresent optional: Binding<Wrapped?>) {
        self.init(get: { optional.wrappedValue != nil }, set: { if !$0 { optional.wrappedValue = nil } })
    }
}
