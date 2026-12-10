import AppKit
import AutoMAAKit
import SwiftUI

enum ActivityRecordPresentation {
    static func title(_ session: ActivitySession, plans: [AutomationPlan]) -> String {
        if let planID = session.planID {
            return plans.first { $0.id == planID }?.displayName ?? "已移除的方案"
        }
        return session.isStandaloneMaintenance ? "MAA 维护" : "较早的运行记录"
    }

    static func context(_ entry: LogEntry, clients: [ClientConfiguration]) -> String? {
        guard let clientID = entry.clientID, let client = clients.first(where: { $0.id == clientID }) else { return nil }
        if let accountID = entry.accountID, let account = client.accounts.first(where: { $0.id == accountID }) {
            return "\(client.displayName) · \(account.displayName)"
        }
        return client.displayName
    }

    static func accountName(_ entry: LogEntry, clients: [ClientConfiguration]) -> String? {
        if let client = clients.first(where: { $0.id == entry.clientID }),
           let account = client.accounts.first(where: { $0.id == entry.accountID }) {
            return "\(client.displayName) · \(account.displayName)"
        }
        if entry.accountID != nil, entry.message.hasPrefix("账号「"), let end = entry.message.range(of: "」：") {
            return String(entry.message.dropFirst(3)[..<end.lowerBound])
        }
        return context(entry, clients: clients)
    }

    static func showsContext(in visibleEntries: [LogEntry], at index: Int) -> Bool {
        let entry = visibleEntries[index]
        guard entry.clientID != nil || entry.accountID != nil else { return false }
        if index == 0 || entry.level == .warning || entry.level == .error { return true }
        let previous = visibleEntries[index - 1]
        return entry.clientID != previous.clientID || entry.accountID != previous.accountID
    }

    static func taskCounts(_ session: ActivitySession) -> String? {
        guard let result = session.runSummary, let progress = result.taskProgressDescription else { return nil }
        let outcomes = ActivityAccountSummary.groups(in: session).flatMap(\.outcomes)
        var parts = [progress]
        if result.failedSteps > outcomes.count(where: { $0.level == .error || $0.fightResult?.status == .failed }) {
            parts.append("\(result.failedSteps) 项失败")
        }
        if result.unconfirmedSteps > outcomes.count(where: { $0.fightResult?.status == .unconfirmed }) {
            parts.append("\(result.unconfirmedSteps) 项结果未确认")
        }
        if result.unexecutedSteps > 0 { parts.append("\(result.unexecutedSteps) 项未执行") }
        if result.pendingWeeklyAnnihilation > 0 { parts.append("\(result.pendingWeeklyAnnihilation) 个账号本周剿灭未完成") }
        return parts.joined(separator: " · ")
    }

    static func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天的记录" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.year().month().day().weekday())
    }

    static func duration(from start: Date, to end: Date) -> String {
        let seconds = max(1, Int(end.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
}

struct ActivityRecordDetail: View {
    @EnvironmentObject private var model: AppModel
    let session: ActivitySession
    let title: String
    let section: ActivityRecordSection
    var navigation: ActivityNavigationRequest?
    @Binding var followsLatest: Bool
    @State private var handledNavigationID: UUID?

    private var logNavigation: ActivityNavigationRequest? {
        navigation?.sessionID == session.id ? navigation : nil
    }

    var body: some View {
        let progress = ActivityRunProgress(history: session, clients: model.configuration.clients)
        let account = progress.filter(model.activityAccountFilter)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ActivityRecordHeader(session: session, title: title)
                ActivityProgressHeader(progress: progress, sessionID: session.id)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if section == .process {
                ActivityLogScrollView(navigation: logNavigation,
                                      followsLatest: $followsLatest, handledNavigationID: $handledNavigationID) {
                    contents(account: account)
                }
                .id(account)
            } else {
                ScrollView { contents(account: account) }
                    .id(account)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func contents(account: ActivityAccountID?) -> some View {
        ActivitySessionContents(session: session, section: section, highlightedEntryID: logNavigation?.entryID,
                                accountFilter: account)
            .padding(.horizontal, 16)
            .padding(.top, section == .process ? 2 : 10).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ActivityRecordHeader: View {
    @EnvironmentObject private var model: AppModel
    let session: ActivitySession
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.title3.weight(.semibold)).textSelection(.enabled)
                ActivityOutcomeLabel(outcome: session.outcome).font(.callout).fixedSize()
                if let information = session.updateInformation {
                    ActionTextButton(title: "更新内容", symbol: "doc.text", help: "查看本次运行的 MAA 更新内容") {
                        model.updateDetailsRequest = .maa(information)
                    }
                }
            }
            Text(metadata).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadata: String {
        let date = Date.FormatStyle.dateTime.year().month().day().hour().minute()
        var parts = [session.startedAt.formatted(session.startBlocker == nil ? date : date.second())]
        if session.endedAt.timeIntervalSince(session.startedAt) >= 1 {
            parts.append(ActivityRecordPresentation.duration(from: session.startedAt, to: session.endedAt))
        }
        if let counts = ActivityRecordPresentation.taskCounts(session) { parts.append(counts) }
        return parts.joined(separator: " · ")
    }
}

enum ActivityRecordSection: CaseIterable, Identifiable {
    case results, process
    var id: Self { self }
    var title: String { self == .results ? "运行结果" : "完整日志" }
    var symbol: String { self == .results ? "checklist" : "list.bullet.rectangle" }
    var help: String {
        self == .results ? "运行结果 · 按账号查看任务结果、掉落与提醒" : "完整日志 · 按时间查看本次运行的全部日志"
    }
}

struct ActivitySessionContents: View {
    @EnvironmentObject private var model: AppModel
    let session: ActivitySession
    var section = ActivityRecordSection.results
    var highlightedEntryID: UUID?
    var accountFilter: ActivityAccountID?
    @State private var feedbackVisibilityID = UUID()

    private var visibleEntries: [LogEntry] {
        session.entries.filter {
            (accountFilter == nil || $0.activityAccountID == accountFilter)
                && (!model.activityOnlyWarnings || $0.level == .warning || $0.level == .error)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if section == .results {
                results
            } else {
                let entries = visibleEntries
                ActivityLogRows(entries: entries,
                                highlightedEntryID: highlightedEntryID, onlyWarnings: $model.activityOnlyWarnings)
                if model.activityOnlyWarnings, entries.isEmpty {
                    Text(accountFilter == nil ? "这次运行没有警告或错误" : "此账号没有警告或错误")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: session.runID, initial: true) { _, runID in
            model.setActivityResultVisible(runID, viewID: feedbackVisibilityID)
        }
        .onDisappear { model.setActivityResultVisible(nil, viewID: feedbackVisibilityID) }
    }

    private var results: some View {
        let summary = ActivityResultSummary(session: session)
        let accounts = summary.accountsInDisplayOrder.filter { accountFilter == nil || $0.id == accountFilter }
        return VStack(alignment: .leading, spacing: 18) {
            if accountFilter == nil, !summary.generalEvents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if session.startBlocker != nil {
                        Text("运行前检查").font(.headline).accessibilityAddTraits(.isHeader)
                    }
                    stripedRows(summary.generalEvents) { entry in
                        resultRow(entry, showsContext: true)
                    }
                }
            }
            if accounts.isEmpty && summary.generalEvents.isEmpty {
                Text("这次运行没有逐项任务记录").font(.callout).foregroundStyle(.secondary)
                if let last = session.entries.last {
                    resultRow(last, showsContext: true).activityTableRow(0)
                }
            }
            ForEach(accounts) { account in
                accountResults(account, summary: summary).id(account.id)
            }
        }
    }

    private func accountResults(_ account: ActivityAccountSummary, summary: ActivityResultSummary) -> some View {
        let name = accountName(account.lastEvent) ?? "历史账号"
        let rows = summary.rows(for: account)
        return VStack(alignment: .leading, spacing: 8) {
            if accountFilter == nil {
                Text(name).font(.headline).accessibilityAddTraits(.isHeader)
            }
            if rows.isEmpty {
                Text("这个账号没有逐项任务记录").font(.callout).foregroundStyle(.secondary)
                Text(account.lastEvent.accountResultMessage).font(.caption).foregroundStyle(.secondary)
            } else {
                stripedRows(rows) { accountRow($0) }
            }
        }
    }

    private func accountRow(_ row: ActivityAccountResultRow) -> some View {
        let tasks = row.tasks
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            if !tasks.isEmpty {
                Text(tasks.map(\.title).joined(separator: "、")).font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: taskLabelWidth, alignment: .leading)
                    .textSelection(.enabled)
            }
            if case .completed = row {
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                accountResult(row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ScaledMetric(relativeTo: .body) private var taskLabelWidth: CGFloat = 68

    @ViewBuilder
    private func accountResult(_ row: ActivityAccountResultRow) -> some View {
        switch row {
        case .notice(let entry, let phases):
            resultRow(entry, showsContext: false, isException: true)
            phaseLines(phases)
        case let .outcome(entry, phases, notices, attempts):
            ForEach(notices) { resultRow($0, showsContext: false) }
            if phases.isEmpty {
                let message = entry.accountResultMessage
                Text(message == (entry.task?.title ?? "") + "已完成" ? "已完成" : message)
                    .font(.body).textSelection(.enabled)
            } else {
                phaseLines(phases)
            }
            ActivityEntryDetails(entry: entry, showsRecordedDrops: entry.task != .fight)
            earlierAttempts(attempts)
        case .supplemental(let task, let phases):
            if task.kind == .unfinished {
                logLink(for: task.entry) { Text("未记录结果").font(.body) }
            } else {
                Text("本次已跳过").font(.body).foregroundStyle(.secondary)
            }
            phaseLines(phases)
        case .phases(let phases):
            phaseLines(phases)
        case .completed:
            Text("已完成").font(.body).foregroundStyle(.secondary).fixedSize()
        }
    }

    private func stripedRows<Item: Identifiable>(_ items: [Item],
                                                @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(alignment: .leading, spacing: 3) { content(item) }
                    .activityTableRow(index, verticalPadding: 8)
            }
        }
    }

    private func phaseLines(_ lines: [ActivityResultLine]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines.indices, id: \.self) { index in resultLine(lines[index]) }
        }
        .textSelection(.enabled)
    }

    private func resultLine(_ line: ActivityResultLine) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(line.title).font(.body).foregroundStyle(.primary)
            if let note = line.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            if let drops = line.drops { Text(drops).font(.callout).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func earlierAttempts(_ entries: [LogEntry]) -> some View {
        if !entries.isEmpty {
            DisclosureGroup("较早的尝试 · \(entries.count) 条") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            logLink(for: entry) { Text(entry.accountResultMessage) }
                            ActivityEntryDetails(entry: entry)
                        }
                        .padding(.leading, 10)
                        .padding(.vertical, 3)
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func accountName(_ entry: LogEntry) -> String? {
        ActivityRecordPresentation.accountName(entry, clients: model.configuration.clients)
    }

    private func resultRow(_ entry: LogEntry, showsContext: Bool, isException: Bool = false) -> some View {
        let line = entry.exceptionLine
        let context = showsContext ? accountName(entry) : nil
        return VStack(alignment: .leading, spacing: 0) {
            logLink(for: entry, enabled: isException || entry.level == .warning || entry.level == .error || session.startBlocker != nil) {
                VStack(alignment: .leading, spacing: 3) {
                    if let context { Text(context).font(.caption).foregroundStyle(.secondary) }
                    resultLine(line)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel([context, line.title, line.note, line.drops].compactMap { $0 }.joined(separator: "，"))
            }
            ActivityEntryDetails(entry: entry, showsRecordedDrops: false)
        }
    }

    @ViewBuilder
    private func logLink(for entry: LogEntry, enabled: Bool = true, @ViewBuilder label: () -> some View) -> some View {
        if enabled && !session.isStandaloneMaintenance {
            Button {
                model.showActivityLog(sessionID: session.id, entryID: entry.id)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在完整日志中查看此条记录")
            .accessibilityHint("在完整日志中查看此条记录")
        } else {
            label()
        }
    }
}

private extension View {
    func activityTableRow(_ index: Int, verticalPadding: CGFloat = 5) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: NSColor.alternatingContentBackgroundColors[index % 2]))
    }
}

struct ActivityLiveLog: View {
    @EnvironmentObject private var model: AppModel
    let entries: [LogEntry]
    var navigation: ActivityNavigationRequest?
    @Binding var followsLatest: Bool
    @State private var handledNavigationID: UUID?

    private var displayedEntries: [LogEntry] {
        model.activityOnlyWarnings ? entries.filter { $0.level == .warning || $0.level == .error } : entries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("实时记录").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Toggle("只看警告与错误", isOn: $model.activityOnlyWarnings)
                    .help("只显示警告与错误")
            }
            .toggleStyle(.checkbox).font(.caption).fixedSize(horizontal: false, vertical: true)

            if displayedEntries.isEmpty {
                ActivityEmptyState(title: entries.isEmpty ? "等待运行记录" : "暂无警告或错误",
                                   symbol: entries.isEmpty ? "clock" : "checkmark.circle")
            } else {
                ActivityLogScrollView(navigation: navigation,
                                      followsLatest: $followsLatest, handledNavigationID: $handledNavigationID) {
                    ActivityLogRows(entries: displayedEntries, highlightedEntryID: navigation?.entryID)
                        .padding(.trailing, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ActivityLogScrollView<Content: View>: View {
    let navigation: ActivityNavigationRequest?
    @Binding var followsLatest: Bool
    @Binding var handledNavigationID: UUID?
    @ViewBuilder var content: () -> Content

    private var pendingNavigation: ActivityNavigationRequest? {
        guard !followsLatest, let navigation, navigation.entryID != nil, navigation.id != handledNavigationID else { return nil }
        return navigation
    }

    var body: some View {
        let request = pendingNavigation
        ScrollViewReader { proxy in
            ScrollView {
                content().background {
                    LogScrollObserver(followsLatest: $followsLatest)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onChange(of: followsLatest, initial: true) { _, follows in
                if follows { handledNavigationID = navigation?.id }
            }
            .task(id: request?.id) {
                guard let request, let entryID = request.entryID else { return }
                await Task.yield()
                guard !Task.isCancelled, !followsLatest, handledNavigationID != request.id else { return }
                proxy.scrollTo(entryID, anchor: .center)
                handledNavigationID = request.id
            }
        }
    }
}

private struct LogScrollObserver: NSViewRepresentable {
    @Binding var followsLatest: Bool

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.followsLatest = $followsLatest
        view.updateObservation()
        if followsLatest { view.scheduleFollow() }
    }

    final class Observer: NSView {
        var followsLatest: Binding<Bool>?
        private weak var scrollView: NSScrollView?
        private weak var document: NSView?
        private var followScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateObservation()
            scheduleFollow()
        }

        func updateObservation() {
            let scroll = window == nil ? nil : enclosingScrollView
            guard scroll !== scrollView || scroll?.documentView !== document else { return }
            scrollView = scroll
            document = scroll?.documentView
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSScrollView.didLiveScrollNotification, object: nil)
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            guard let scroll, let document else { return }
            center.addObserver(self, selector: #selector(userScrolled(_:)), name: NSScrollView.didLiveScrollNotification, object: scroll)
            for view in [document, scroll.contentView] {
                view.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(layoutChanged(_:)), name: NSView.frameDidChangeNotification, object: view)
            }
        }

        @objc private func layoutChanged(_ notification: Notification) { scheduleFollow() }

        func scheduleFollow() {
            guard followsLatest?.wrappedValue == true, scrollView != nil, !followScheduled else { return }
            followScheduled = true
            // Lazy rows can change the document height again after a scroll reveals them.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                followScheduled = false
                guard followsLatest?.wrappedValue == true, let scrollView, let document else { return }
                let clip = scrollView.contentView
                let content = clip.convert(document.bounds, from: document)
                var lastPage = clip.bounds
                guard lastPage.height > 0, content.height > lastPage.height else { return }
                lastPage.origin.y = clip.isFlipped ? content.maxY - lastPage.height : content.minY
                let origin = clip.constrainBoundsRect(lastPage).origin
                guard abs(origin.y - clip.bounds.minY) > 0.5 else { return }
                clip.scroll(to: origin)
                scrollView.reflectScrolledClipView(clip)
            }
        }

        @objc private func userScrolled(_ notification: Notification) {
            guard followsLatest?.wrappedValue == true, let scroll = notification.object as? NSScrollView,
                  let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let remaining = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            if remaining > 2 { followsLatest?.wrappedValue = false }
        }
    }
}

struct ActivityLogRows: View {
    @EnvironmentObject private var model: AppModel
    let entries: [LogEntry]
    var showsContext = true
    var highlightedEntryID: UUID?
    var onlyWarnings: Binding<Bool>?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("时间").frame(width: 58, alignment: .leading).accessibilityAddTraits(.isHeader)
                Text("信息").frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let onlyWarnings {
                    Toggle("只看警告与错误", isOn: onlyWarnings)
                        .toggleStyle(.checkbox).fixedSize()
                        .help("只显示警告与错误")
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                ActivityEventRow(entry: entry,
                    context: showsContext
                        ? ActivityRecordPresentation.context(entry, clients: model.configuration.clients) : nil,
                    showsContextSubtitle: showsContext && ActivityRecordPresentation.showsContext(in: entries, at: index))
                    .activityTableRow(index)
                    .overlay(alignment: .leading) {
                        if highlightedEntryID == entry.id { Rectangle().fill(Color.maaAccent).frame(width: 3) }
                    }
                    .accessibilityAddTraits(highlightedEntryID == entry.id ? .isSelected : [])
                    .id(entry.id)
            }
        }
    }
}

struct ActivityEventRow: View {
    let entry: LogEntry
    let context: String?
    let showsContextSubtitle: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let outcome = entry.terminalOutcome {
                        ActivityOutcomeIcon(outcome: outcome)
                    }
                    Text(entry.message).font(.callout).textSelection(.enabled)
                        .foregroundStyle(entry.messageColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityValue(context ?? "")
                        .accessibilityHint(entry.level.displayName)
                }
                if showsContextSubtitle, let context {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                ActivityEntryDetails(entry: entry)
            }
            Spacer(minLength: 0)
        }
        .help(context ?? entry.level.displayName)
    }
}

struct ActivityEmptyState: View {
    let title: String
    let symbol: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title).font(.callout.weight(.medium))
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
