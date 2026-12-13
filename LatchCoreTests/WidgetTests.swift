import XCTest
@testable import LatchCore

final class WidgetTests: XCTestCase {
    private func json(_ text: String) -> Any {
        try! JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    func testTemplatesReadPathsAndCounts() {
        let body = json("""
        {"data": {"sites_up": 13, "sites_total": 14, "headline": "api down", "ratio": 0.5, "live": true,
                  "sites": [{"name": "a", "online": true}, {"name": "b", "online": false}, {"name": "c", "online": true}]}}
        """)
        XCTAssertEqual(JSONTemplate.render("{data.sites_up}/{data.sites_total} up", json: body), "13/14 up")
        XCTAssertEqual(JSONTemplate.render("{data.sites.1.name}", json: body), "b")
        XCTAssertEqual(JSONTemplate.render("{count:data.sites}", json: body), "3")
        XCTAssertEqual(JSONTemplate.render("{count:data.sites[online=false]}", json: body), "1")
        XCTAssertEqual(JSONTemplate.render("{data.ratio} {data.live}", json: body), "0.5 true")
        XCTAssertEqual(JSONTemplate.render("[{data.missing}]", json: body), "[]")
    }

    func testPulsewisePresetStatus() {
        let preset = WidgetConfig.pulsewise()
        let healthy = JSONTemplate.snapshot(for: preset, json: json("""
        {"data": {"state": "ok", "value": "14/14 up", "headline": "All up, 210 ms average", "dashboard_url": "https://pulsewise.app/d"}}
        """))
        XCTAssertEqual(healthy.value, "14/14 up")
        XCTAssertEqual(healthy.status, .ok)
        XCTAssertEqual(healthy.openURL, "https://pulsewise.app/d")

        let slow = JSONTemplate.snapshot(for: preset, json: json("""
        {"data": {"state": "warning", "value": "820 ms", "headline": "api.example.com response time up 40%"}}
        """))
        XCTAssertEqual(slow.status, .warn)
        XCTAssertEqual(slow.detail, "api.example.com response time up 40%")
        XCTAssertNil(slow.openURL)

        XCTAssertEqual(JSONTemplate.snapshot(for: preset, json: json(#"{"data": {"state": "down"}}"#)).status, .bad)
    }

    func testPulsewiseListsSignalsUnderTheValue() {
        let preset = WidgetConfig.pulsewise()
        let busy = JSONTemplate.snapshot(for: preset, json: json("""
        {"data": {"state": "down", "value": "1 down", "headline": "a.com down", "sites_total": 14, "sites_up": 13,
          "signals": [
            {"severity": "down", "site": "a.com", "message": "Down for 12 min"},
            {"severity": "warning", "site": "b.com", "message": "Response time up 41%"},
            {"severity": "warning", "site": null, "message": "Incident open"},
            {"severity": "warning", "site": "c.com", "message": "Certificate expires in 5 days"},
            {"severity": "warning", "site": "d.com", "message": "Broken links"}]}}
        """))
        XCTAssertEqual(busy.badge, "13/14 up")
        XCTAssertEqual(busy.lines.map(\.title), ["a.com", "b.com", ""])
        XCTAssertEqual(busy.lines.map(\.status), [.bad, .warn, .warn])
        XCTAssertEqual(busy.lines[2].detail, "Incident open")
        XCTAssertEqual(busy.moreLines, 2)

        let quiet = JSONTemplate.snapshot(for: preset, json: json(#"{"data": {"state": "ok", "signals": []}}"#))
        XCTAssertNil(quiet.badge)
        XCTAssertTrue(quiet.lines.isEmpty)
    }

    func testPulsewiseWidgetsFromBeforeTheListGainIt() throws {
        let old = #"[{"kind":"custom","name":"Pulsewise","url":"https://pulsewise.app/api/v1/summary"}]"#
        let config = try XCTUnwrap(try JSONDecoder().decode([WidgetConfig].self, from: Data(old.utf8)).first)
        XCTAssertEqual(config.listPath, "data.signals")
        XCTAssertEqual(config.badgeTemplate, WidgetConfig.pulsewise().badgeTemplate)
    }

    func testOlderConfigFilesStillLoad() throws {
        let old = #"[{"id":"11111111-1111-1111-1111-111111111111","kind":"custom","name":"X","url":"https://a.b","okValue":"0"}]"#
        let configs = try JSONDecoder().decode([WidgetConfig].self, from: Data(old.utf8))
        XCTAssertEqual(configs.first?.warnValue, "")
        XCTAssertEqual(configs.first?.keyHeader, "Authorization")
    }

    func testWeatherSnapshot() throws {
        let place = Weather.Place(name: "Brisbane", latitude: -27.47, longitude: 153.03)
        let snapshot = try XCTUnwrap(Weather.snapshot(from: json("""
        {"current": {"temperature_2m": 27.6, "weather_code": 2, "is_day": 1},
         "daily": {"temperature_2m_max": [31.2], "temperature_2m_min": [21.8]}}
        """), place: place))
        XCTAssertEqual(snapshot.value, "28°")
        XCTAssertEqual(snapshot.detail, "Brisbane  H 31° L 22°")
        XCTAssertEqual(snapshot.symbol, "cloud.sun.fill")
        XCTAssertEqual(Weather.place(from: json(#"{"results": [{"name": "Brisbane", "latitude": -27.4, "longitude": 153.0}]}"#))?.name, "Brisbane")
        XCTAssertNil(Weather.place(from: json(#"{"generationtime_ms": 1}"#)), "an unknown city has no results key")
    }

    func testGitActivitySkipsNoiseAndReadsTheLatest() throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z")!
        let events = json("""
        [
          {"type": "WatchEvent", "repo": {"name": "joel/x"}, "payload": {}, "created_at": "2026-12-13T11:59:00Z"},
          {"type": "PullRequestEvent", "repo": {"name": "joel/latch"}, "created_at": "2026-12-13T06:00:00Z",
           "payload": {"action": "closed", "number": 7, "pull_request": {"merged": true, "title": "Widgets", "number": 7, "html_url": "https://github.com/joel/latch/pull/7"}}},
          {"type": "PushEvent", "repo": {"name": "joel/latch"}, "created_at": "2026-12-12T06:00:00Z",
           "payload": {"ref": "refs/heads/master", "head": "abc", "commits": [{"sha": "abc", "message": "fix: thing\\n\\nbody"}]}}
        ]
        """)
        let latest = try XCTUnwrap(GitActivity.snapshot(fromEvents: events, now: now))
        XCTAssertEqual(latest.value, "Widgets")
        XCTAssertEqual(latest.detail, "Merged latch #7, 6h ago")
        XCTAssertEqual(latest.openURL, "https://github.com/joel/latch/pull/7")

        let untitled = try XCTUnwrap(GitActivity.snapshot(fromEvents: json("""
        [{"type": "PullRequestEvent", "repo": {"name": "joel/frankie"}, "created_at": "2026-12-13T11:00:00Z",
          "payload": {"action": "opened", "number": 76, "pull_request": {"number": 76}}}]
        """), now: now))
        XCTAssertEqual(untitled.value, "Pull request #76")
        XCTAssertEqual(untitled.openURL, "https://github.com/joel/frankie/pull/76")
        XCTAssertEqual(untitled.titleSource?.absoluteString, "https://api.github.com/repos/joel/frankie/pulls/76")

        let push = try XCTUnwrap(GitActivity.snapshot(fromEvents: json("""
        [{"type": "PushEvent", "repo": {"name": "joel/latch"}, "created_at": "2026-12-12T12:00:00Z",
          "payload": {"ref": "refs/heads/master", "head": "abc", "commits": [{"sha": "abc", "message": "fix: thing\\n\\nbody"}]}}]
        """), now: now))
        XCTAssertEqual(push.value, "fix: thing")
        XCTAssertEqual(push.detail, "latch master, 1d ago")
        XCTAssertEqual(push.openURL, "https://github.com/joel/latch/commit/abc")
    }

    func testChangedConfigDropsItsOldSnapshot() {
        let center = WidgetCenter(directory: nil, session: URLSession(configuration: .ephemeral)) { _ in nil }
        var config = WidgetConfig.weather(city: "")
        center.setConfigs([config])
        config.city = "Paris"
        center.setConfigs([config])
        XCTAssertNil(center.snapshots[config.id]?.value.nilIfEmpty, "a new city must not show the old city's weather")
        XCTAssertEqual(center.configs.count, 1)
        center.setConfigs(Array(repeating: WidgetConfig.gitActivity(), count: 5))
        XCTAssertEqual(center.configs.count, WidgetConfig.maxCount)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
