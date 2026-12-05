import Foundation
@testable import FasterSwiper_Core

final class FakeDarwinNotificationRegistrar: @unchecked Sendable {
    private let lock = NSLock()
    private var nextID = 0
    private var activeHandlers: [Int: (name: String, handler: @Sendable () -> Void)] = [:]
    private var _registeredNames: [String] = []
    private var _cancelCount = 0

    var registeredNames: [String] {
        lock.withLock { _registeredNames }
    }

    var activeObserverCount: Int {
        lock.withLock { activeHandlers.count }
    }

    var cancelCount: Int {
        lock.withLock { _cancelCount }
    }

    func register(
        name: String,
        handler: @escaping @Sendable () -> Void
    ) -> PermissionsMonitor.DarwinNotificationCancellation? {
        let id: Int = lock.withLock {
            let id = nextID
            nextID += 1
            activeHandlers[id] = (name, handler)
            _registeredNames.append(name)
            return id
        }
        return { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.activeHandlers.removeValue(forKey: id) != nil {
                    self._cancelCount += 1
                }
            }
        }
    }

    func post(name: String) {
        let handlers: [@Sendable () -> Void] = lock.withLock {
            activeHandlers.values.filter { $0.name == name }.map(\.handler)
        }
        for handler in handlers {
            handler()
        }
    }
}
