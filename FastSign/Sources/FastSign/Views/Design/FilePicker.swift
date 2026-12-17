import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Files in copy mode, in place of SwiftUI's `fileImporter`. The importer opens files in place: Files hands the
    /// app a bookmark to resolve, and a re-signed copy of FastSign can be refused it (NSCocoaErrorDomain 257), after
    /// which Files' Open button does nothing at all. In copy mode Files puts a copy inside FastSign's own container,
    /// which every signature can read. `onPick` gets at least one URL; cancelling calls nothing.
    func filePicker(isPresented: Binding<Bool>, types: [UTType], multiple: Bool = false,
                    onPick: @escaping ([URL]) -> Void) -> some View {
        modifier(FilePicker(isPresented: isPresented, types: types, multiple: multiple, onPick: onPick))
    }
}

private struct FilePicker: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let multiple: Bool
    let onPick: ([URL]) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isPresented) { _, shown in
            guard shown else { return }
            let done: ([URL]) -> Void = { urls in
                isPresented = false
                if !urls.isEmpty { onPick(urls) }
            }
            if !FilePickerPresenter.present(types: types, multiple: multiple, done: done) { isPresented = false }
        }
    }
}

@MainActor
private enum FilePickerPresenter {
    /// Presents from whatever is on top (a sheet, a full-screen cover), as `fileImporter` would. False when there's
    /// nothing to present from.
    static func present(types: [UTType], multiple: Bool, done: @escaping ([URL]) -> Void) -> Bool {
        guard let top = topController() else { return false }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = multiple
        let delegate = Delegate(done: done)
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &Delegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        top.present(picker, animated: true)
        return true
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow
            ?? scenes.compactMap(\.keyWindow).first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        nonisolated(unsafe) static var key: UInt8 = 0
        let done: ([URL]) -> Void
        init(done: @escaping ([URL]) -> Void) { self.done = done }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            done(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            done([])
        }
    }
}
