import SwiftUI

/// The good old `State`, without the macro from the iOS 27.1 SDK.
///
/// With that SDK, `@State` turns into something that needs `LazyState`, which doesn't exist on iOS 18, so the app
/// crashed before it even opened. This one's been around since iOS 13. Use `@ViewState` everywhere.
typealias ViewState<Value> = SwiftUI.State<Value>
