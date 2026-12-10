import AutoMAAKit
import SwiftUI

struct ClientListOrder: Equatable {
    struct Row: Identifiable, Equatable {
        let id: ClientWorkspaceSelection
        let clientIndex: Int
        let accountIndex: Int?
    }

    let rows: [Row]

    init(_ clients: [ClientConfiguration]) {
        rows = clients.enumerated().flatMap { index, client in
            let header = Row(id: .client(client.id), clientIndex: index, accountIndex: nil)
            return [header] + client.accounts.enumerated().map { offset, account in
                Row(id: .account(clientID: client.id, accountID: account.id), clientIndex: index, accountIndex: offset)
            }
        }
    }

    func moving(_ source: IndexSet, to destination: Int, in clients: [ClientConfiguration]) -> [ClientConfiguration]? {
        guard source.count == 1, let index = source.first, rows.indices.contains(index),
              (0...rows.count).contains(destination), self == ClientListOrder(clients) else { return nil }
        let row = rows[index]
        var result = clients
        if let account = row.accountIndex {
            let offset = destination - (index - account)
            guard (0...clients[row.clientIndex].accounts.count).contains(offset),
                  offset != account, offset != account + 1 else { return nil }
            result[row.clientIndex].accounts.move(fromOffsets: IndexSet(integer: account), toOffset: offset)
        } else {
            // A drop within a client’s accounts inserts after that whole group.
            let offset = rows.prefix(destination).count { $0.accountIndex == nil }
            guard offset != row.clientIndex, offset != row.clientIndex + 1 else { return nil }
            result.move(fromOffsets: IndexSet(integer: row.clientIndex), toOffset: offset)
        }
        return result
    }
}
