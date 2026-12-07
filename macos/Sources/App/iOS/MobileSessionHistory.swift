#if os(iOS) || ION_MOBILE_TESTS
  import Foundation
  import Combine

  /// Local references only: host details remain in the host store/encrypted vault.
  @MainActor final class MobileSessionHistory: ObservableObject {
    @Published private(set) var ids: [UUID]
    private let defaults: UserDefaults
    private static let key = "ion.mobile.ssh-recent.v1"
    init(defaults: UserDefaults = .standard) {
      self.defaults = defaults
      var seen = Set<UUID>()
      ids = (defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:))
        .filter { seen.insert($0).inserted }.prefix(10).map { $0 }
    }
    func record(_ id: UUID) {
      ids = [id] + ids.filter { $0 != id }.prefix(9)
      defaults.set(ids.map(\.uuidString), forKey: Self.key)
    }
    func recentHosts(in hosts: [MobileHost]) -> [MobileHost] {
      ids.compactMap { id in hosts.first { $0.id == id } }
    }
  }
#endif
