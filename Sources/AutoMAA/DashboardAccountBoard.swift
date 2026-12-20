import SwiftUI

struct DashboardAccountBoard: View {
    let accounts: DashboardAccounts
    let scheduleNeedsAttention: Bool
    let planName: String
    let openSchedule: () -> Void
    @State private var selected: ActivityAccountID?

    private var selection: ActivityAccountID? {
        guard accounts.rows.count > 1, accounts.rows.contains(where: { $0.id == selected }) else { return nil }
        return selected
    }

    var body: some View {
        let metrics = accounts.metrics(for: selection)
        VStack(alignment: .leading, spacing: 9) {
            if accounts.rows.count > 1 { selector }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    sanity(metrics)
                    weekly(metrics)
                    schedule(metrics)
                }
                .frame(minWidth: 510)
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    sanity(metrics)
                    HStack(alignment: .top, spacing: 8) { weekly(metrics); schedule(metrics) }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let footnote = metrics.footnote {
                Text(footnote).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if accounts.rows.count > 1, selection == nil { accountRows }
        }
        .onChange(of: accounts.rows.map(\.id)) { _, ids in
            if ids.count < 2 || selected.map({ !ids.contains($0) }) == true { selected = nil }
        }
    }

    private func sanity(_ metrics: DashboardBoardMetrics) -> some View {
        DashboardMetricCard(metric: metrics.sanity, symbol: "bolt.fill")
    }

    private func weekly(_ metrics: DashboardBoardMetrics) -> some View {
        DashboardMetricCard(metric: metrics.weekly, symbol: "scope")
    }

    private func schedule(_ metrics: DashboardBoardMetrics) -> some View {
        Button(action: openSchedule) {
            DashboardMetricCard(metric: metrics.schedule, symbol: "calendar", opensDetail: true,
                                tint: scheduleNeedsAttention ? .orange : .secondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("查看「\(planName)」的定时设置")
        .accessibilityHint("打开「\(planName)」的执行安排")
    }

    private var selector: some View {
        let rows = accounts.rows
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                choice(nil)
                ForEach(rows.prefix(3)) { row in choice(row) }
                if rows.count > 3 { accountMenu(Array(rows.dropFirst(3)), title: "更多账号") }
            }
            .fixedSize()
            HStack(spacing: 4) {
                choice(nil)
                accountMenu(rows, title: "选择账号")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("查看账号")
    }

    private var scopeHint: String {
        "仅切换查看范围，开始新一轮仍会运行方案内的全部 \(accounts.rows.count) 个账号。"
    }

    private func choice(_ row: DashboardAccountRow?) -> some View {
        let title = row.map { accountTitle($0) } ?? "全部"
        return Button {
            selected = row?.id
        } label: {
            DashboardAccountLabel(title: title, monogramName: row?.name, selected: selection == row?.id)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.map { "查看\($0.clientName)的\(title)" } ?? "查看全部账号")
        .accessibilityAddTraits(selection == row?.id ? .isSelected : [])
        .help((row.map { "\($0.clientName) · \(title)" } ?? "查看全部账号") + "\n" + scopeHint)
        .accessibilityHint(scopeHint)
    }

    private func accountMenu(_ rows: [DashboardAccountRow], title: String) -> some View {
        let current = rows.first { $0.id == selection }
        return Menu {
            ForEach(rows) { row in
                Button {
                    selected = row.id
                } label: {
                    if selection == row.id {
                        Label(accountTitle(row), systemImage: "checkmark")
                    } else {
                        Text(accountTitle(row))
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                DashboardAccountLabel(title: current.map { accountTitle($0) } ?? title,
                                      monogramName: current?.name, selected: current != nil)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(title + "\n" + scopeHint)
        .accessibilityHint(scopeHint)
    }

    private func accountTitle(_ row: DashboardAccountRow) -> String {
        let matches = accounts.rows.filter { $0.name == row.name }
        guard matches.count > 1 else { return row.name }
        let siblings = matches.filter { $0.clientName == row.clientName }
        let base = "\(row.clientName) · \(row.name)"
        guard siblings.count > 1, let index = siblings.firstIndex(where: { $0.id == row.id }) else { return base }
        return "\(base)（\(index + 1)）"
    }

    private var accountRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(accounts.rows.prefix(3)) { row in
                let title = accountTitle(row)
                Divider()
                Button {
                    selected = row.id
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(title).font(.callout.weight(.medium)).foregroundStyle(.primary)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(minWidth: 70, maxWidth: .infinity, alignment: .leading)
                        Text("\(row.sanity.title) · \(row.sanity.value)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.sanity.detail).multilineTextAlignment(.trailing)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption2)
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .padding(.horizontal, 4).padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看\(row.clientName) · \(title)\n\(scopeHint)")
                .accessibilityHint(scopeHint)
            }
            if accounts.rows.count > 3 {
                Text("另有 \(accounts.rows.count - 3) 个账号，可在上方切换")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }
}

private struct DashboardAccountLabel: View {
    let title: String
    let monogramName: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: 5) {
            if let monogramName { AccountMonogram(name: monogramName, isSelected: selected, size: 20) }
            Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 120)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.callout.weight(selected ? .semibold : .regular))
        .foregroundStyle(selected ? Color.maaAccent : .secondary)
        .padding(.horizontal, 7).frame(minHeight: 28)
        .background(selected ? Color.maaAccent.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}

private struct DashboardMetricCard: View {
    let metric: DashboardMetric
    let symbol: String
    var opensDetail = false
    var tint: Color = .secondary

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    Text(metric.title).fontWeight(.medium)
                    if opensDetail {
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                    }
                }
                .font(.caption).foregroundStyle(tint)
                Text(metric.value).font(.title2.weight(.semibold)).foregroundStyle(.primary)
                    .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if !metric.detail.isEmpty {
                    Text(metric.detail).font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                if let fraction = metric.fraction {
                    ProgressView(value: fraction).progressViewStyle(.linear).tint(.maaAccent)
                        .controlSize(.small).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
    }
}
