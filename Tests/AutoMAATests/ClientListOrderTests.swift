import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Client and account drag order")
struct ClientListOrderTests {
    @Test("dragging a client reorders the whole group, including empty groups")
    func clientGroups() {
        let first = client(2), second = client(0), third = client(3)
        let clients = [first, second, third]
        let order = ClientListOrder(clients)
        #expect(order.moving([0], to: 4, in: clients) == [second, first, third])
        #expect(order.moving([0], to: 6, in: clients) == [second, third, first])
        #expect(order.moving([4], to: 0, in: clients) == [third, first, second])
        #expect(order.moving([3], to: order.rows.count, in: clients) == [first, third, second])
        #expect(order.moving([0], to: 2, in: clients) == nil)
    }

    @Test("accounts can move to either edge within their own client only")
    func withinClient() throws {
        let first = client(1), second = client(3), third = client(1)
        let clients = [first, second, third]
        let order = ClientListOrder(clients)
        let moved = try #require(order.moving([3], to: 6, in: clients))
        let accounts = second.accounts
        #expect(moved[1].accounts == [accounts[1], accounts[2], accounts[0]])
        #expect(moved[0] == first)
        #expect(moved[2] == third)
        #expect(ClientListOrder(moved).moving([5], to: 3, in: moved) == clients)
        #expect(order.moving([4], to: 2, in: clients) == nil)
        #expect(order.moving([5], to: 7, in: clients) == nil)
        #expect(order.moving([1], to: order.rows.count, in: clients) == nil)
    }

    @Test("a drop cannot overwrite concurrent edits or act on stale identities")
    func staleDrop() throws {
        var clients = [client(2), client(1)]
        let order = ClientListOrder(clients)
        clients[0].accounts[0].enabled = false
        let moved = try #require(order.moving([1], to: 3, in: clients))
        #expect(!moved[0].accounts[1].enabled)
        #expect(order.moving([1], to: 3, in: moved) == nil)
        #expect(order.moving([1, 2], to: 3, in: clients) == nil)
        #expect(order.moving([6], to: 1, in: clients) == nil)
        #expect(order.moving([3], to: -1, in: clients) == nil)
        clients.removeFirst()
        #expect(order.moving([0], to: 3, in: clients) == nil)
    }

    private func client(_ count: Int) -> ClientConfiguration {
        ClientConfiguration(name: "演示客户端", kind: .official, appPath: "", address: "127.0.0.1:52381",
            profileName: "test-\(UUID())", bundleIdentifier: "org.example.automaa.order",
            accounts: (0..<count).map { AccountConfiguration(name: "账号 \($0)") })
    }
}
