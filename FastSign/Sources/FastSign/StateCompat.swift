import SwiftUI

/// Classic `SwiftUI.State` property wrapper without invoking the iOS 27.1 SDK `@State` macro.
///
/// The iOS 27.1 SDK redefines `@State` as `SwiftUIMacros.StateMacro`, which expands `@State` properties
/// into `SwiftUICore.LazyState` (`_$s7SwiftUI9LazyStateV12wrappedValueACyxGxyXA_tcfC`). iOS 18.6's
/// `SwiftUICore.framework` does not export that symbol, causing dyld to abort at launch on iOS 18.
/// Using `@ViewState` resolves directly to `@propertyWrapper SwiftUI.State`, which has existed since iOS 13.
typealias ViewState<Value> = SwiftUI.State<Value>
