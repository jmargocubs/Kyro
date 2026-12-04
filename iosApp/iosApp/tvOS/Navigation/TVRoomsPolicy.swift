import Foundation

enum TVInterfaceLayout {
    static let roomsKey = "kyro.tvos.rooms.enabled"
}

enum TVRoom: String, CaseIterable, Hashable {
    case home = "Home"
    case watch = "Watch"
    case live = "Live"
    case listen = "Listen"
}

/// Keep focus identity independent of labels, artwork, and the current order.
enum TVRoomEntryFocus {
    static func target<ID: Hashable>(remembered: ID?, available: [ID]) -> ID? {
        if let remembered, available.contains(remembered) { return remembered }
        return available.first
    }
}
