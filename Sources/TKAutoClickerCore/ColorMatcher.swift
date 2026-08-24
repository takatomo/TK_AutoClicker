import Foundation

public enum ColorMatcher {
    public static func matches(_ sample: SRGBColor, target: SRGBColor, tolerance: UInt8) -> Bool {
        channelDistance(sample.red, target.red) <= Int(tolerance)
            && channelDistance(sample.green, target.green) <= Int(tolerance)
            && channelDistance(sample.blue, target.blue) <= Int(tolerance)
    }

    private static func channelDistance(_ lhs: UInt8, _ rhs: UInt8) -> Int {
        abs(Int(lhs) - Int(rhs))
    }
}
