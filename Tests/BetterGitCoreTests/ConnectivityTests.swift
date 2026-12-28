import Foundation
import Testing

@testable import BetterGitCore

@Suite struct ConnectivityTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"))
    func disconnected() async throws {
        do {
            _ = try await GitHub.pulls("sample/Reader", open: true, cursor: nil)
            Issue.record("Expected an offline error")
        } catch {
            #expect(error.localizedDescription == "Offline")
        }
    }

    @Test(arguments: [
        ("error connecting to api.github.com", "Offline"),
        ("dial tcp: lookup api.github.com: no such host", "Offline"),
        ("fatal: Could not resolve host: github.com", "Offline"),
        ("connect: network is unreachable", "Offline"),
        ("The Internet connection appears to be offline.", "Offline"),
        ("connect: host is down", "Offline"),
        ("gh: internal server error (HTTP 502)", "GitHub is unavailable. Try again later."),
        ("gh: Bad credentials (HTTP 401)", "Sign in with gh auth login."),
        ("gh: API rate limit exceeded (HTTP 403)", "GitHub rate limit reached. Try again later."),
        ("gh: Resource not accessible by integration (HTTP 403)", "Check your access to this repository."),
        ("gh: Not Found (HTTP 404)", "Check your access to this repository."),
    ])
    func diagnosesWithoutShowingDiagnostics(message: String, expected: String) async throws {
        do {
            _ = try await Command.run(
                "/bin/sh", ["-c", #"echo "$1 private" >&2; exit 1"#, "test", message], cap: 128, online: true)
            Issue.record("Expected a failure")
        } catch {
            #expect(error.localizedDescription == expected)
        }
    }

    @Test func drainsDiagnosticsWithoutPollutingOutput() async throws {
        let result = try await Command.run(
            "/bin/sh", ["-c", "head -c 262144 /dev/zero >&2; printf clean"], cap: 16, online: true)
        #expect(result.string == "clean")
        #expect(!result.truncated)
    }
}
