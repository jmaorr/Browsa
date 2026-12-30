import Foundation

/// A colour as plain sRGB numbers, 0...1, so code without AppKit or UIKit can work one out.
public struct SpaceRGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}
