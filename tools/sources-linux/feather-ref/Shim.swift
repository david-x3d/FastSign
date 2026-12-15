// Stand-in for SwiftUI's Color, which Linux lacks. Feather decodes tintColor as a hex string (Color+Codable.swift):
// any string is accepted and anything else fails the decode, which is all that matters for parity.
import Foundation

public struct Color: Decodable, Hashable, Sendable {
    public var hex: String
    public init(from decoder: Decoder) throws {
        hex = try decoder.singleValueContainer().decode(String.self)
    }
}
