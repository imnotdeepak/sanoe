import Foundation

/// Volume units Sanoe accepts for water (§3). Millilitres are the canonical stored unit (§4, §12).
nonisolated enum VolumeUnit: String, CaseIterable, Sendable {
    case millilitre
    case litre
    /// US customary fluid ounce. Imperial fluid ounces are not supported yet (open in ADR 0006, P0.12).
    case usFluidOunce

    /// Exact factor to millilitres. The US fluid ounce is defined as 29.5735295625 ml.
    var millilitresPerUnit: Double {
        switch self {
        case .millilitre: 1
        case .litre: 1000
        case .usFluidOunce: 29.573_529_562_5
        }
    }
}

/// A volume in canonical millilitres.
nonisolated struct Volume: Equatable, Comparable, Sendable {
    let millilitres: Double

    init(millilitres: Double) {
        self.millilitres = millilitres
    }

    init(_ value: Double, _ unit: VolumeUnit) {
        millilitres = value * unit.millilitresPerUnit
    }

    func value(in unit: VolumeUnit) -> Double {
        millilitres / unit.millilitresPerUnit
    }

    static func < (lhs: Volume, rhs: Volume) -> Bool {
        lhs.millilitres < rhs.millilitres
    }
}
