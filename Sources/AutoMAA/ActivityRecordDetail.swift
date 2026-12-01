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

    static func listSummary(_ session: ActivitySession, attempts: Int = 1) -> String {
        if let blocker = session.startBlocker {
            return attempts > 1 ? "\(blocker.title) · \(attempts) 次尝试" : blocker.title
        }
        var parts: [String] = []
        if let summary = session.runSummary {
            let resolved = summary.completedSteps + summary.unnecessarySteps + summary.manuallyHandledSteps
            parts.append("\(resolved)/\(summary.totalSteps) 项")
            if summary.failedSteps > 0 { parts.append("\(summary.failedSteps) 项失败") }
            else if summary.unconfirmedSteps > 0 { parts.append("\(summary.unconfirmedSteps) 项结果未确认") }
            else if summary.pendingWeeklyAnnihilation > 0 { parts.append("本周剿灭未完成") }
        } else {
            parts.append("\(session.entries.count) 条记录")
        }
        if parts.count == 1 {
            let notices = session.warningCount + session.errorCount
            if notices > 0, session.outcome == .completed { parts.append("\(notices) 条提醒") }
            else if session.endedAt > session.startedAt {
                parts.append(duration(from: session.startedAt, to: session.endedAt))
            }
        }
        return parts.joined(separator: " · ")
    }

    static func summary(_ session: ActivitySession) -> String {
        guard let result = session.runSummary else { return session.outcome.title }
        let handled = result.completedSteps + result.unnecessarySteps + result.manuallyHandledSteps
        let outcomes = ActivityAccountSummary.groups(in: session).flatMap(\.outcomes)
        var parts = [session.outcome.title, "\(handled)/\(result.totalSteps) 项已处理"]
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
        VStack(spacing: 0) {
            ActivityRecordHeader(session: session, title: title)
                .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if section == .process {
                ActivityLogScrollView(navigation: logNavigation,
                                      followsLatest: $followsLatest, handledNavigationID: $handledNavigationID) {
                    contents
                }
            } else {
                ScrollView { contents }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var contents: some View {
        ActivitySessionContents(session: session, section: section, highlightedEntryID: logNavigation?.entryID)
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
        let summary = ActivityRecordPresentation.summary(session)
        parts.append(summary)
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
    @State private var feedbackVisibilityID = UUID()

    private var attentionEntries: [LogEntry] { session.entries.filter { $0.level == .warning || $0.level == .error } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if section == .results {
                results
            } else {
                ActivityLogRows(entries: model.activityOnlyWarnings ? attentionEntries : session.entries,
                                highlightedEntryID: highlightedEntryID, onlyWarnings: $model.activityOnlyWarnings)
                if model.activityOnlyWarnings, attentionEntries.isEmpty {
                    Text("这次运行没有警告或错误").font(.callout).foregroundStyle(.secondary)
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
        let accounts = summary.accountsInDisplayOrder
        return VStack(alignment: .leading, spacing: 12) {
            if !summary.generalEvents.isEmpty {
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
            }
            ForEach(accounts) { account in
                if account.id != accounts.first?.id { Divider() }
                accountResults(account, summary: summary)
            }
        }
    }

    private func accountResults(_ account: ActivityAccountSummary, summary: ActivityResultSummary) -> some View {
        let name = accountName(account.lastEvent) ?? "历史账号"
        let events = summary.eventsByAccount[account.id] ?? []
        let handled = account.handledTasks
        let unfinished = account.supplementalTasks.filter { $0.kind == .unfinished }
        let skipped = account.supplementalTasks.filter { $0.kind == .skipped }
        let fightLines = account.fightLines
        // Settled phases can survive even when the final fight report is missing.
        let fightRowID = account.fight?.id ?? unfinished.first { $0.entry.task == .fight }?.id
        let hasStandalonePhases = fightRowID == nil && !fightLines.isEmpty
        let phaseIndex = events.count + unfinished.count
        let handledStart = phaseIndex + (hasStandalonePhases ? 1 : 0)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !handled.isEmpty {
                    Text(account.handledLabel).font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                stripedRows(events) { entry in
                    resultRow(entry, showsContext: false)
                    if entry.id == fightRowID && !fightLines.isEmpty { phaseLines(fightLines) }
                }
                stripedRows(unfinished, startingAt: events.count) { task in
                    Text(task.title).font(.callout)
                    if task.id == fightRowID && !fightLines.isEmpty { phaseLines(fightLines) }
                }
                if hasStandalonePhases {
                    phaseLines(fightLines).activityTableRow(phaseIndex)
                }
                stripedRows(handled, startingAt: handledStart) { entry in
                    if entry.task == .fight { phaseLines(fightLines) }
                    else { Text(entry.accountResultMessage).font(.callout) }
                    ActivityEntryDetails(entry: entry, showsRecordedDrops: entry.task != .fight)
                    earlierAttempts(summary.earlierFailuresByOutcome[entry.id])
                }
                stripedRows(skipped, startingAt: handledStart + handled.count) { task in
                    Text(task.title).font(.callout).foregroundStyle(.secondary)
                }
                if events.isEmpty && fightLines.isEmpty && handled.isEmpty && account.supplementalTasks.isEmpty {
                    Text("这个账号没有逐项任务记录").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 2)
    }

    private func stripedRows<Item: Identifiable>(_ items: [Item], startingAt offset: Int = 0,
                                                @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(alignment: .leading, spacing: 3) { content(item) }
                    .activityTableRow(offset + index)
            }
        }
    }

    private func phaseLines(_ lines: [ActivityResultLine]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines.indices, id: \.self) { index in resultLine(lines[index]) }
        }
    }

    private func resultLine(_ line: ActivityResultLine, titleColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(line.title).font(.callout).foregroundStyle(titleColor)
            if let note = line.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            if let drops = line.drops { Text(drops).font(.callout).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    @ViewBuilder
    private func earlierAttempts(_ entries: [LogEntry]?) -> some View {
        if let entries {
            DisclosureGroup("较早的尝试 · \(entries.count) 条") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.accountResultMessage).textSelection(.enabled)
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

    private func resultRow(_ entry: LogEntry, showsContext: Bool) -> some View {
        let line = entry.exceptionLine
        let context = showsContext ? accountName(entry) : nil
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                if let context {
                    Text(context).font(.caption).foregroundStyle(.secondary)
                }
                resultLine(line, titleColor: entry.messageColor)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel([context, line.title, line.note, line.drops].compactMap { $0 }.joined(separator: "，"))
            .accessibilityHint(entry.level.displayName)
            ActivityEntryDetails(entry: entry, showsRecordedDrops: false)
        }
    }
}

private extension View {
    func activityTableRow(_ index: Int) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 5)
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
                        Image(systemName: outcome.symbol)
                            .foregroundStyle(outcome.color)
                            .accessibilityHidden(true)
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
