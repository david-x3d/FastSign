// There's no SwiftUI on Linux, so this stands in for Color. Feather takes any text as a colour and fails on anything
// else, and that's all we need.
import Foundation

public struct Color: Decodable, Hashable, Sendable {
    public var hex: String
    public init(from decoder: Decoder) throws {
        hex = try decoder.singleValueContainer().decode(String.self)
    }
}
