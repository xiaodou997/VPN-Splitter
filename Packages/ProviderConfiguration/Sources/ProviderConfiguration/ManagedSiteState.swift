// SPDX-License-Identifier: MIT

/// What the extension can say about one website of the list, without its name or address.
public enum ManagedSiteState: Equatable, Sendable {
    /// Not asked yet; no address known; none that can be used as the list says; so many in use.
    case looking, unanswered, unusable, used(Int)

    var byte: UInt8 {
        switch self {
        case .looking: 0
        case .used(let count): UInt8(clamping: min(max(count, 1), 253))
        case .unusable: 254
        case .unanswered: 255
        }
    }
    init(byte: UInt8) {
        self = switch byte {
        case 0: .looking
        case 254: .unusable
        case 255: .unanswered
        default: .used(Int(byte))
        }
    }
}
