import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppFetchTests {
  @Test(arguments: ["*.com", "*.EXAMPLE.com", "-api.example.com", "api..example.com", "api.example.com.", "api.example.com/path", "api.\u{202e}com"])
  func refusesInvalidManifestHosts(_ host: String) {
    let grants = AppGrants(declared: ["fetch": .init(hosts: ["api.example.com", host])])

    #expect(!grants.unknown.isEmpty)
    #expect(!grants.allows(.fetch))
    #expect(grants.hosts.isEmpty)
  }

  @Test func hostsMatchExactlyOrBySubdomain() {
    let hosts = ["api.example.com", "*.cdn.example"]

    #expect(FetchRules.allows("api.example.com", in: hosts))
    #expect(FetchRules.allows("API.Example.com", in: hosts))
    #expect(FetchRules.allows("img.cdn.example", in: hosts))
    #expect(!FetchRules.allows("cdn.example", in: hosts))
    #expect(!FetchRules.allows("evilcdn.example", in: hosts))
    #expect(!FetchRules.allows("example.com", in: hosts))
    #expect(!FetchRules.allows("api.example.com.evil.net", in: hosts))
  }

  @Test(arguments: ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.1.1", "100.64.0.1", "0.0.0.0", "224.0.0.1",
                    "::1", "::", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "::ffff:127.0.0.1", "::ffff:192.168.0.1",
                    "64:ff9b::a00:1", "64:ff9b:1::a00:1", "2002:c0a8:101::", "::7f00:1", "::a00:1", "not an address"])
  func localAddressesAreNotPublic(_ address: String) {
    #expect(!FetchRules.isPublic(address))
  }

  @Test(arguments: ["198.18.0.1", "198.19.255.255", "192.0.0.8", "192.0.2.1", "198.51.100.1", "203.0.113.1",
                    "fec0::1", "feff::1", "2001::1", "2001:0:ffff::1", "2001:db8::1", "100::1", "100::ffff:ffff:ffff:ffff",
                    "::ffff:0:192.168.1.1", "::ffff:0:127.0.0.1"])
  func specialRangesAreNotPublic(_ address: String) {
    #expect(!FetchRules.isPublic(address))
  }

  @Test(arguments: ["198.17.255.255", "198.20.0.1", "192.0.1.1", "192.0.3.1", "198.51.99.1", "198.51.101.1", "203.0.112.1", "203.0.114.1",
                    "fe7f::1", "2001:1::1", "2001:4860::8888", "2001:db9::1", "2001:db7::1", "100:0:0:1::1", "::ffff:0:8.8.8.8"])
  func neighborsOfSpecialRangesArePublic(_ address: String) {
    #expect(FetchRules.isPublic(address))
  }

  @Test(arguments: ["93.184.215.14", "172.32.0.1", "8.8.8.8", "2606:2800:21f:cb07:6820:80da:af6b:8b2c", "::ffff:8.8.8.8", "64:ff9b::808:808", "2002:808:808::"])
  func publicAddressesArePublic(_ address: String) {
    #expect(FetchRules.isPublic(address))
  }

  @Test(arguments: ["https://-x.example.org:8443/", "https://+x.example.org/", "https://x-.example.org/", "https://a..example.org/",
                    "https://evil.com%2F.example.org/"])
  func malformedHostsUnderAWildcardAreRefused(_ address: String) throws {
    let url = try #require(URL(string: address))

    #expect(throws: FetchRules.Refusal.self) { try FetchRules.check(url, hosts: ["*.example.org"]) }
  }

  @Test func wellFormedHostsUnderAWildcardPass() throws {
    try FetchRules.check(URL(string: "https://x-y.example.org/")!, hosts: ["*.example.org"])
    try FetchRules.check(URL(string: "https://API.Example.org/")!, hosts: ["*.example.org"])
  }

  @Test func onlyHTTPSToAListedHostPasses() throws {
    let hosts = ["api.example.com"]

    try FetchRules.check(URL(string: "https://api.example.com/items?page=2")!, hosts: hosts)
    #expect(throws: FetchRules.Refusal.self) { try FetchRules.check(URL(string: "http://api.example.com/items")!, hosts: hosts) }
    #expect(throws: FetchRules.Refusal.self) { try FetchRules.check(URL(string: "https://other.example.com/")!, hosts: hosts) }
    #expect(throws: FetchRules.Refusal.self) { try FetchRules.check(URL(string: "https://user:pass@api.example.com/")!, hosts: hosts) }
    #expect(throws: FetchRules.Refusal.self) { try FetchRules.check(URL(string: "file:///etc/hosts")!, hosts: hosts) }
  }

  @Test func aNameThatResolvesToThisMacIsRefused() async {
    await #expect(throws: FetchRules.Refusal.self) { _ = try await FetchRules.publicAddresses(of: "localhost") }
  }

  @Test func redirectRewritesPostAndStripsCrossOriginAuthorization() throws {
    let original = URL(string: "https://api.example.com/items")!
    let target = URL(string: "https://api.example.com:8443/items")!
    var request = try FetchRequest(url: original, method: "POST", headers: ["Authorization": "test", "Content-Type": "application/json"], body: Data([42]))

    request.follow(target, status: 302)

    #expect(request.url == target)
    #expect(request.method == "GET")
    #expect(request.body == nil)
    #expect(request.headers.isEmpty)
  }

  @Test func crossHostRedirectKeepsOnlyDescriptiveHeaders() throws {
    let original = URL(string: "https://api.example.com/items")!
    let target = URL(string: "https://cdn.example.com/items")!
    var request = try FetchRequest(url: original, method: "POST", headers: ["X-Api-Key": "secret", "Authorization": "test", "Content-Type": "application/json"], body: Data([42]))

    request.follow(target, status: 307)

    #expect(request.headers == ["content-type": "application/json"])
  }

  @Test func sameOriginTemporaryRedirectPreservesMethodAndBody() throws {
    let original = URL(string: "https://api.example.com/items")!
    let target = URL(string: "https://api.example.com:443/other")!
    let payload = Data([42])
    var request = try FetchRequest(url: original, method: "POST", headers: ["Authorization": "test"], body: payload)

    request.follow(target, status: 307)

    #expect(request.method == "POST")
    #expect(request.body == payload)
    #expect(request.headers["authorization"] == "test")
  }

  @Test func askAllowsFiftyCallsAnAppADay() {
    var budget = AskBudget()
    let morning = Date(timeIntervalSince1970: 1_800_000_000)
    let tomorrow = morning.addingTimeInterval(86_400)

    let spent = (0..<AskBudget.daily).map { _ in budget.spend("/apps/pantry", on: morning) }
    let fiftyFirst = budget.spend("/apps/pantry", on: morning)
    let otherApp = budget.spend("/apps/timers", on: morning)
    let nextDay = budget.spend("/apps/pantry", on: tomorrow)

    #expect(!spent.contains(false))
    #expect(!fiftyFirst)
    #expect(otherApp)
    #expect(nextDay)
    #expect(budget.counts == ["/apps/pantry": 1])
  }

  @Test func theFetcherRefusesBeforeConnecting() async {
    let fetcher = AppFetcher(hosts: ["localhost", "api.example.com"])

    await #expect(throws: FetchRules.Refusal.self) { _ = try await fetcher.fetch(URL(string: "https://localhost/")!, method: "GET", headers: [:], body: nil) }
    await #expect(throws: FetchRules.Refusal.self) { _ = try await fetcher.fetch(URL(string: "http://api.example.com/")!, method: "GET", headers: [:], body: nil) }
    await #expect(throws: FetchRules.Refusal.self) { _ = try await fetcher.fetch(URL(string: "https://example.org/")!, method: "GET", headers: [:], body: nil) }
  }
}
