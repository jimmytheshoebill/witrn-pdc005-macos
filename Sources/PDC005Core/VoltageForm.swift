import Foundation

/// The voltage form's contents, and the one place that turns them into a setting.
public struct VoltageForm: Equatable, Sendable {
    public enum Unit: String, CaseIterable, Sendable { case whole, milli }

    public var mode = VoltageSetting.Mode.fixed
    public var fixedMV = 5000
    public var voltText = "5"
    public var voltUnit = Unit.whole
    public var ampText = "3"
    public var ampUnit = Unit.whole
    public var epr = false
    public var emark = true

    private static func parse(_ text: String, _ unit: Unit) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        return unit == .whole ? UserInput.milli(fromUnits: t) : UserInput.milli(fromMilli: t)
    }
    public var millivolts: Int? { mode.isFixed ? fixedMV : Self.parse(voltText, voltUnit) }
    public var milliamps: Int? { mode.hasCurrent ? Self.parse(ampText, ampUnit) : 0 }

    public var eprForced: Bool { VoltageSetting.needsEPR(millivolts: millivolts ?? 0) }
    public var eprOn: Bool { epr || eprForced }
    public var emarkForced: Bool { VoltageSetting.needsEmark(milliamps: milliamps ?? 0, epr: eprOn) }
    public var emarkOn: Bool { emark || emarkForced }

    public var setting: Result<VoltageSetting, Error> {
        Result {
            guard let mv = millivolts else { throw CableError.invalidVoltage("Enter the voltage as a number, for example \(voltUnit == .whole ? "8.4" : "8400").") }
            guard let ma = milliamps else { throw CableError.invalidVoltage("Enter the current as a number, for example \(ampUnit == .whole ? "2.5" : "2500").") }
            return try VoltageSetting(mode: mode, millivolts: mv, milliamps: ma, epr: eprOn, emark: emarkOn)
        }
    }

    public init() {}
    public init(_ s: StoredVoltage) {
        mode = s.mode
        if VoltageSetting.fixedChoices.contains(s.millivolts) { fixedMV = s.millivolts }
        voltText = Self.plain(s.millivolts)
        if s.mode.hasCurrent { ampText = Self.plain(s.milliamps) }
        epr = s.epr
        emark = s.emark
    }
    private static func plain(_ milli: Int) -> String { VoltageSetting.volts(milli).replacingOccurrences(of: " V", with: "") }

    /// Switching units keeps the value.
    public mutating func setVoltUnit(_ u: Unit) { Self.convert(&voltText, &voltUnit, to: u) }
    public mutating func setAmpUnit(_ u: Unit) { Self.convert(&ampText, &ampUnit, to: u) }
    private static func convert(_ text: inout String, _ unit: inout Unit, to new: Unit) {
        guard new != unit else { return }
        if let v = parse(text, unit) { text = new == .whole ? plain(v) : String(v) }
        unit = new
    }
}
