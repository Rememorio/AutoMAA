import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Push settings")
@MainActor
struct PushSettingsTests {
    @Test("saving tests the new key through a fresh Runner and rolls back failed tests and edits")
    func edit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "feishu-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let dirs = AppDirectories(root: root)
        try dirs.prepare()
        let runner = root.appending(path: "stub")
        let script = #"""
        #!/bin/zsh
        [[ $# == 1 && $1 == --push ]] || exit 1
        cd "$(/usr/bin/dirname "$0")" || exit 1
        request="$(/bin/cat)"
        case "$request" in
          *'"create"'*'fixture-key'*) echo create >> operations ;;
          *'fixture-key'*) exit 1 ;;
          *'"authorize"'*) echo authorize >> operations ;;
          *'"send"'*)
            echo send >> operations
            if [[ -f fail ]]; then echo keychain; exit 1; fi ;;
          *'"remove"'*) echo remove >> operations ;;
          *) exit 1 ;;
        esac
        echo ok
        """#
        try Data(script.utf8).write(to: runner)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runner.path)
        let model = AppModel(directories: dirs, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
                             managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false,
                             allowsAutomaticMAAMaintenance: false, runnerExecutableURL: runner)
        let credentials = ["address": "https://open.feishu.cn/open-apis/bot/v2/hook/00000000-0000-0000-0000-000000000000",
                           "secret": "fixture-key"]
        try await model.applyPushSettings(for: .feishu, previous: nil, credentials: credentials, events: [.failure], remove: false)
        var settings = try #require(model.configuration.notifications[.feishu])
        #expect(settings.enabled)
        let raw = try String(contentsOf: dirs.configuration, encoding: .utf8)
        #expect(!raw.contains("fixture-key") && !raw.contains("hook/") && !raw.contains("open.feishu.cn"))
        settings.enabled = false
        #expect(model.savePushSettings(settings, for: .feishu))
        try await model.applyPushSettings(for: .feishu, previous: settings, credentials: nil, events: [.attention], remove: false)
        settings.events = [.attention]
        #expect(try ConfigurationStore(directories: dirs).load().notifications[.feishu] == settings)

        let fail = root.appending(path: "fail")
        try Data().write(to: fail)
        await #expect(throws: PushError.keychain) {
            try await model.applyPushSettings(for: .feishu, previous: settings, credentials: credentials, events: [.started], remove: false)
        }
        #expect(model.configuration.notifications[.feishu] == settings)
        #expect(try ConfigurationStore(directories: dirs).load().notifications[.feishu] == settings)
        try FileManager.default.removeItem(at: fail)
        try FileManager.default.removeItem(at: dirs.configuration)
        try FileManager.default.createDirectory(at: dirs.configuration, withIntermediateDirectories: false)
        await #expect(throws: CocoaError.self) {
            try await model.applyPushSettings(for: .feishu, previous: settings, credentials: credentials, events: [.started], remove: false)
        }
        #expect(model.configuration.notifications[.feishu] == settings)
        try FileManager.default.removeItem(at: dirs.configuration)
        try await model.applyPushSettings(for: .feishu, previous: settings, credentials: nil, events: [], remove: true)
        #expect(try ConfigurationStore(directories: dirs).load().notifications[.feishu] == nil)
        let actions = try String(contentsOf: root.appending(path: "operations"), encoding: .utf8)
        #expect(actions.split(separator: "\n") == [
            "create", "authorize", "send",
            "create", "authorize", "send", "remove",
            "create", "authorize", "send", "remove",
            "remove"
        ])
    }
}
