import Foundation
@testable import FuelGaugeCore
import Testing

@Suite struct AntigravityReaderTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The shape `agy usage --json` prints, trimmed to the fields Fuel Gauge reads.
    let json = #"""
    {"conversation_id":"","status":"SUCCESS","response":"…","duration_seconds":0,"num_turns":0,
     "command":{"name":"usage","data":{"description":"…","groups":[
       {"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon","buckets":[
         {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly",
          "remaining_fraction":0.97,"reset_time":"2026-12-13T18:02:13Z"},
         {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h",
          "remaining_fraction":0.75,"reset_time":"2026-12-06T23:02:13Z"}]},
       {"name":"Claude and GPT models","buckets":[
         {"id":"3p-weekly","window":"weekly","remaining_fraction":0.5,"reset_time":"2026-12-13T18:02:13Z"}]}
     ]}}}
    """#

    @Test func readsTheGeminiLimits() throws {
        let readings = AntigravityReader.readings(from: Data(json.utf8), at: now)
        #expect(readings.count == 2)
        let fiveHour = try #require(readings.first { $0.limit == "gemini-5h" })
        #expect(fiveHour.provider == .antigravity)
        #expect(fiveHour.windowMinutes == 300)
        #expect(abs(fiveHour.usedPercent - 25) < 0.0001)
        #expect(fiveHour.resetsAt == (try? Date("2026-12-06T23:02:13Z", strategy: .iso8601)))
        #expect(fiveHour.at == now)
        let weekly = try #require(readings.first { $0.limit == "gemini-weekly" })
        #expect(weekly.windowMinutes == 10080)
        #expect(abs(weekly.usedPercent - 3) < 0.0001)
    }

    @Test func leavesOutTheClaudeAndGPTGroup() {
        let readings = AntigravityReader.readings(from: Data(json.utf8), at: now)
        #expect(!readings.contains { $0.limit.hasPrefix("3p") })
    }

    @Test func skipsUnusedLimitsWithAnEpochReset() {
        let unused = #"""
        {"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """#
        #expect(AntigravityReader.readings(from: Data(unused.utf8), at: now).isEmpty)
    }

    @Test func nothingWhenTheCommandFails() {
        let failed = #"{"status":"ERROR","response":"not signed in"}"#
        #expect(AntigravityReader.readings(from: Data(failed.utf8), at: now).isEmpty)
        #expect(AntigravityReader.readings(from: Data("not json".utf8), at: now).isEmpty)
    }

    @Test func windowLengths() {
        #expect(AntigravityReader.windowMinutes("5h") == 300)
        #expect(AntigravityReader.windowMinutes("weekly") == 10080)
        #expect(AntigravityReader.windowMinutes("daily") == 1440)
        #expect(AntigravityReader.windowMinutes("monthly") == nil)
    }

    @Test func missingCLIReadsNothing() {
        #expect(AntigravityReader(executable: nil).read().isEmpty)
        #expect(!AntigravityReader(executable: nil).isInstalled)
    }
}
