import Foundation

@main
struct SessionHistoryTests {
  @MainActor static func main() {
    let suite = "io.mamahuhu.ion.session-history-tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = MobileSessionHistory(defaults: defaults)
    precondition(history.ids.isEmpty)
    var first = MobileHost()
    first.name = "Private host name"
    first.hostname = "private.example"
    first.username = "private-user"
    var second = MobileHost()
    second.hostname = "another.example"
    history.record(first.id)
    history.record(second.id)
    history.record(first.id)
    precondition(
      history.ids == [first.id, second.id],
      "Recent entries must move to the front without duplication")
    precondition(history.recentHosts(in: [second, first]).map(\.id) == [first.id, second.id])
    precondition(
      history.recentHosts(in: [second]).map(\.id) == [second.id],
      "Deleted or locked hosts must not be exposed")
    let saved = defaults.dictionaryRepresentation().description
    precondition(
      !saved.contains("private.example") && !saved.contains("Private host name")
        && !saved.contains("private-user"), "History must persist only IDs")
    let reloaded = MobileSessionHistory(defaults: defaults)
    precondition(reloaded.ids == history.ids, "History must survive app restart without connecting")
    for _ in 0..<20 { history.record(UUID()) }
    precondition(history.ids.count == 10, "History must be bounded")
    defaults.set(
      ["invalid", first.id.uuidString, first.id.uuidString], forKey: "ion.mobile.ssh-recent.v1")
    precondition(
      MobileSessionHistory(defaults: defaults).ids == [first.id],
      "Malformed and duplicated references must be ignored")
    print(
      "PASS: 7 recent-session scenarios, including persistence, privacy, removal, ordering and bounds"
    )
  }
}
