import Foundation

/// Strict parsing of what a person types as a voltage or current.
public enum UserInput {
    /// "8.4" (volts) gives 8400. Digits with at most three decimals; nothing is rounded.
    public static func milli(fromUnits text: String) -> Int? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Array($0.utf8) }
        guard (1...2).contains(parts.count), let whole = digits(parts[0], 1...5) else { return nil }
        guard parts.count == 2 else { return whole * 1000 }
        guard let fraction = digits(parts[1], 1...3) else { return nil }
        return whole * 1000 + fraction * [100, 10, 1][parts[1].count - 1]
    }

    /// "8400" (millivolts) gives 8400.
    public static func milli(fromMilli text: String) -> Int? { digits(Array(text.utf8), 1...6) }

    private static func digits(_ s: [UInt8], _ allowed: ClosedRange<Int>) -> Int? {
        guard allowed.contains(s.count), s.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return s.reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }
}
