import Foundation
import Synchronization

// In-memory, synthetic credential store. Host checks never open the real app Keychain.
struct SharedKeychain {
    private static let value = Mutex<String?>(nil)
    init(service: String, accessGroup: String?) {}
    func set(_ value: String, for account: String) -> Bool {
        Self.value.withLock { $0 = value }
        return true
    }
    func get(_ account: String) -> String? { Self.value.withLock { $0 } }
    func delete(_ account: String) -> Bool {
        Self.value.withLock { $0 = nil }
        return true
    }
}
