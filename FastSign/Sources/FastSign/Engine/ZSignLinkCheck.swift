import Foundation
import ZSign

enum ZSignLinkCheck {
    /// Forces zsign + libcrypto into the binary (temporary until the engine lands).
    static func touch() -> Int32 {
        var out: UnsafeMutableRawPointer?
        var len = 0
        return zs_cms_content(nil, 0, &out, &len)
    }
}
