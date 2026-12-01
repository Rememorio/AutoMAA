import SwiftUI

struct ShoppingItemList: View {
    private struct Row: Identifiable {
        let id = UUID()
        var name: String
    }

    let title: String
    @Binding var values: [String]
    @State private var rows: [Row]
    @State private var selection: UUID?
    @FocusState private var focusedRow: UUID?
    @Environment(\.defaultMinListRowHeight) private var rowHeight

    init(title: String, values: Binding<[String]>) {
        self.title = title
        _values = values
        _rows = State(initialValue: values.wrappedValue.map { Row(name: $0) })
    }

    private var names: [String] {
        rows.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout)
            VStack(alignment: .leading, spacing: 0) {
                ScrollViewReader { reader in
                    List(selection: $selection) {
                        ForEach($rows) { $row in
                            TextField("商品名", text: $row.name)
                                .textFieldStyle(.plain)
                                .focused($focusedRow, equals: row.id)
                                .accessibilityLabel("\(title)商品名")
                                .tag(row.id)
                        }
                        .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.plain)
                    .accessibilityLabel(title)
                    .frame(height: rowHeight * CGFloat(min(4, max(2, rows.count))) + 8)
                    .onChange(of: focusedRow) { _, id in
                        if let id { selection = id; reader.scrollTo(id) }
                    }
                }
                Divider()
                HStack(spacing: 12) {
                    Button {
                        let row = Row(name: "")
                        rows.append(row)
                        focusedRow = row.id
                        selection = row.id
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加\(title)商品")
                    .help("添加商品")
                    Button {
                        rows.removeAll { $0.id == selection }
                        selection = nil
                    } label: {
                        Image(systemName: "minus")
                    }
                    .accessibilityLabel("移除\(title)所选商品")
                    .help("移除所选商品")
                    .disabled(selection == nil)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
            }
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator) }
        }
        .onChange(of: names) { _, edited in
            if edited != values { values = edited }
        }
        .onChange(of: values) { _, updated in
            if updated != names {
                rows = updated.map { Row(name: $0) }
                selection = nil
            }
        }
    }
}
