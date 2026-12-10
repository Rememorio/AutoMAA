import Foundation
import XCTest
@testable import AutoMAAKit

final class AccountSanityTests: XCTestCase {
    func testStoreKeepsSnapshotsSeparateAcrossClientsAccountsAndServers() throws {
        let directories = AppDirectories(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: directories.root) }
        let store = AccountSanityStore(directories: directories)
        let account = AccountConfiguration(name: "测试账号", accountSelector: "fixture-selector")
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: "", address: "127.0.0.1:65497",
                                         profileName: "test", bundleIdentifier: "dev.automaa.tests.sanity", accounts: [account])
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let reading = SanityReading(current: 160, maximum: 135, observedAt: timestamp)
        XCTAssertNil(try store.load().reading(client: client, account: account))
        try store.record(reading, client: client, account: account)
        XCTAssertEqual(try store.load().reading(client: client, account: account), reading)
        XCTAssertFalse(try String(contentsOf: directories.accountSanity, encoding: .utf8).contains(account.accountSelector))

        var otherClient = client
        otherClient.id = UUID()
        var otherServer = client
        otherServer.kind = .bilibili
        var editedAccount = account
        editedAccount.accountSelector = "fixture-new-selector"
        let otherAccount = AccountConfiguration(name: account.name, accountSelector: account.accountSelector)
        let saved = try store.load()
        XCTAssertNil(saved.reading(client: otherClient, account: account))
        XCTAssertNil(saved.reading(client: otherServer, account: account))
        XCTAssertNil(saved.reading(client: client, account: otherAccount))
        XCTAssertNil(saved.reading(client: client, account: editedAccount))

        var renamed = account
        renamed.name = "新显示名称"
        renamed.accountSelector = "  " + account.accountSelector
        XCTAssertEqual(saved.reading(client: client, account: renamed), reading)
        try store.record(reading, client: otherServer, account: account)
        XCTAssertEqual(try store.invalidate(client: client, account: account), reading)
        XCTAssertNil(try store.invalidate(client: client, account: account))
        XCTAssertEqual(try store.load().reading(client: client, account: account)?.isReliable, false)
        XCTAssertEqual(try store.load().reading(client: otherServer, account: account), reading)

        let older = SanityReading(current: 12, maximum: 135, observedAt: timestamp.addingTimeInterval(-1))
        try store.record(older, client: client, account: account)
        XCTAssertEqual(try store.load().reading(client: client, account: account)?.current, 160)
        XCTAssertEqual(try store.load().reading(client: client, account: account)?.isReliable, false)
        try store.record(reading, client: client, account: account)
        XCTAssertEqual(try store.load().reading(client: client, account: account), reading)
    }
}
