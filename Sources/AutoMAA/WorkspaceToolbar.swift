import AppKit
import SwiftUI

struct WorkspaceToolbarAction {
    let id: String
    let title: String
    let symbol: String
    var isEnabled = true
    var handler: () -> Void = {}
    var menu: [WorkspaceToolbarMenuItem]?
}

enum WorkspaceToolbarMenuItem {
    case action(String, isEnabled: Bool = true, handler: () -> Void)
    case separator
}

struct WorkspaceToolbarMode {
    let title: String
    let symbol: String
    let help: String
}

struct WorkspaceToolbarModes {
    let options: [WorkspaceToolbarMode]
    let selectedIndex: Int
    let select: (Int) -> Void
}

extension View {
    func workspaceToolbar(for page: SidebarSelection, title: String, actions: [WorkspaceToolbarAction] = [],
                          detailActions: [WorkspaceToolbarAction] = [],
                          modes: WorkspaceToolbarModes? = nil, followsLatest: Binding<Bool>? = nil) -> some View {
        background(WorkspaceToolbarAttachment(page: page, title: title, actions: actions, detailActions: detailActions,
                                              modes: modes, followsLatest: followsLatest)
            .frame(width: 0, height: 0))
    }
}

private struct WorkspaceToolbarAttachment: NSViewRepresentable {
    @Environment(\.workspaceChrome) private var chrome
    let page: SidebarSelection
    let title: String
    let actions: [WorkspaceToolbarAction]
    let detailActions: [WorkspaceToolbarAction]
    let modes: WorkspaceToolbarModes?
    let followsLatest: Binding<Bool>?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        chrome?.setPage(for: page, title: title, actions: actions, detailActions: detailActions, modes: modes,
                        followsLatest: followsLatest)
    }
}

@MainActor
private final class WorkspaceToolbarTarget: NSObject {
    var handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invokeToolbarAction(_ sender: Any?) { handler() }
}

@MainActor
final class WorkspaceChromeController: NSObject, NSToolbarDelegate {
    static let sidebarID = NSToolbarItem.Identifier("AutoMAA.Sidebar")
    static let sidebarDividerID = NSToolbarItem.Identifier("AutoMAA.SidebarDivider")
    static let titleID = NSToolbarItem.Identifier("AutoMAA.PageTitle")
    static let detailDividerID = NSToolbarItem.Identifier("AutoMAA.DetailDivider")
    static let detailID = NSToolbarItem.Identifier("AutoMAA.DetailControls")
    static let followLatestID = NSToolbarItem.Identifier("AutoMAA.FollowLatest")
    static let runID = NSToolbarItem.Identifier("AutoMAA.RunControls")
    static let resumeID = NSToolbarItem.Identifier("AutoMAA.ResumeControl")
    static let stopID = NSToolbarItem.Identifier("AutoMAA.StopControl")

    let toolbar = NSToolbar(identifier: "AutoMAA.Workspace.\(UUID().uuidString)")
    private weak var window: NSWindow?
    private weak var splitController: WorkspaceSplitController?
    private weak var model: AppModel?
    private(set) weak var detailSplit: NSSplitView?
    private let titleField = NSTextField(labelWithString: "AutoMAA")
    private var titleWidth: NSLayoutConstraint?
    private var pageActions: [WorkspaceToolbarAction] = []
    private var detailActions: [WorkspaceToolbarAction] = []
    private var pageItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private var pageSymbols: [NSToolbarItem.Identifier: String] = [:]
    private var actionTargets: [String: WorkspaceToolbarTarget] = [:]
    private var modes: WorkspaceToolbarModes?
    private var modesGroup: NSToolbarItemGroup?
    private var followsLatest: Binding<Bool>?
    private lazy var followLatestItem: NSToolbarItemGroup = {
        let title = "跟随最新"
        let group = NSToolbarItemGroup(itemIdentifier: Self.followLatestID,
            images: [symbol("arrow.down.to.line", title)], selectionMode: .selectAny, labels: [title],
            target: self, action: #selector(toggleFollowLatest(_:)))
        configure(group)
        group.label = title
        let overflow = NSMenuItem(title: title, action: #selector(toggleFollowLatest(_:)), keyEquivalent: "")
        overflow.target = self
        group.menuFormRepresentation = overflow
        return group
    }()
    private var resumeTarget: PlanResumeTarget?
    private var runPresentation = WorkspaceRunControlState.Presentation.hidden
    private var expectsColumns: Bool?
    private(set) var middleColumnWidth = WorkspaceLayout.initialMiddleWidth
    private lazy var stopItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: Self.stopID)
        item.label = "安全停止"
        item.image = symbol("stop.fill", "安全停止")
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = #selector(stopCurrentOperation(_:))
        item.visibilityPriority = .user
        return item
    }()
    private lazy var runGroup = NSToolbarItemGroup(itemIdentifier: Self.runID,
        images: [symbol("stop.fill", "安全停止"), symbol("play.fill", "运行方案")],
        selectionMode: .momentary, labels: ["安全停止", "运行方案"],
        target: self, action: #selector(performRunControl(_:)))
    private lazy var resumeItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: Self.resumeID)
        item.label = "继续上次"
        item.image = symbol("arrow.clockwise", item.label)
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = #selector(resumeLastRun(_:))
        item.visibilityPriority = .high
        return item
    }()

    override init() {
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        if #available(macOS 15, *) { toolbar.allowsDisplayModeCustomization = false }
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleWidth = titleField.widthAnchor.constraint(equalToConstant: 140)
        titleWidth?.isActive = true
        configure(runGroup)
        runGroup.label = "运行控制"
        runGroup.visibilityPriority = .user
    }

    func attach(to window: NSWindow, splitController: WorkspaceSplitController) {
        self.window = window
        self.splitController = splitController
        window.title = titleField.stringValue
        window.titleVisibility = .hidden
        let initialFrame = window.toolbar === toolbar ? nil : window.frame
        let savedFrame = window.frameAutosaveName.isEmpty ? nil :
            UserDefaults.standard.string(forKey: "NSWindow Frame \(window.frameAutosaveName)")
        // Keep column headers outside the toolbar's scroll-edge backdrop.
        window.styleMask.remove(.fullSizeContentView)
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .line
        window.toolbarStyle = .unified
        if window.toolbar !== toolbar { window.toolbar = toolbar }
        // AppKit otherwise grows the restored window when installing its toolbar.
        if let initialFrame, !window.styleMask.contains(.fullScreen) {
            if let savedFrame {
                window.setFrame(from: savedFrame)
            } else if window.frame != initialFrame {
                window.setFrame(initialFrame, display: false)
            }
        }
        reconcileItems()
    }

    func toggleSidebar(_ sender: Any?) { splitController?.toggleSidebar(sender) }
    var canToggleSidebar: Bool { splitController != nil }
    private var isSidebarCollapsed: Bool { splitController?.splitViewItems.first?.isCollapsed == true }

    func sidebarVisibilityDidChange() {
        updateTitleWidth()
        reconcileItems()
    }

    func setPage(for page: SidebarSelection? = nil, title: String, actions: [WorkspaceToolbarAction], detailActions: [WorkspaceToolbarAction] = [],
                 modes: WorkspaceToolbarModes? = nil, followsLatest: Binding<Bool>? = nil) {
        // The outgoing hosting view can still update after its replacement has installed its toolbar.
        if let page, let selection = model?.selection {
            switch selection {
            case .client, .account:
                guard page == .clients else { return }
            default:
                guard page == selection else { return }
            }
        }
        titleField.stringValue = title
        titleField.toolTip = title
        titleField.setAccessibilityLabel(title)
        window?.title = title
        pageActions = actions
        self.detailActions = detailActions
        for action in actions + detailActions { updatePageItem(action) }
        updateModes(modes)
        self.followsLatest = followsLatest
        if let followsLatest { updateFollowLatest(isOn: followsLatest.wrappedValue) }
        updateTitleWidth()
        reconcileItems()
    }

    func setRunControls(model: AppModel) {
        self.model = model
        switch model.selection {
        case .overview: expectsColumns = false
        case let .plan(id): expectsColumns = model.configuration.plans.contains { $0.id == id }
        case .clients, .client, .account, .activity: expectsColumns = true
        }
        let state = WorkspaceRunControlState(model: model)
        runPresentation = model.selection == .overview ? .hidden : state.presentation
        let stopLabel = state.canStop ? state.stopHelp : "安全停止"
        updateSegment(runGroup, index: 0, enabled: state.canStop, help: state.stopHelp, label: stopLabel)
        updateSegment(runGroup, index: 1, enabled: state.canStart, help: state.startHelp, label: state.startLabel)
        resumeTarget = state.resumeTarget
        resumeItem.isEnabled = state.canResume
        resumeItem.toolTip = state.resumeHelp
        stopItem.label = stopLabel
        stopItem.image?.accessibilityDescription = stopLabel
        stopItem.isEnabled = state.canStop
        stopItem.toolTip = state.stopHelp
        if expectsColumns == false { detailSplit = nil }
        reconcileItems()
    }

    func setDetailSplit(_ split: NSSplitView) {
        guard expectsColumns != false else { return }
        guard detailSplit !== split else { return }
        detailSplit = split
        if let item = toolbar.items.first(where: { $0.itemIdentifier == Self.detailDividerID }) as? NSTrackingSeparatorToolbarItem {
            item.splitView = split
        }
        updateTitleWidth()
        reconcileItems()
    }

    func removeDetailSplit(_ split: NSSplitView) {
        guard detailSplit === split else { return }
        // A replacement column controller takes over the tracking item in the same layout pass.
        guard expectsColumns != true else { return }
        detailSplit = nil
        updateTitleWidth()
        reconcileItems()
    }

    func rememberMiddleColumnWidth(_ width: CGFloat, for split: NSSplitView) {
        guard detailSplit === split, width.isFinite, WorkspaceLayout.middleWidths.contains(width) else { return }
        middleColumnWidth = width
    }

    var itemIdentifiers: [NSToolbarItem.Identifier] {
        var ids = [Self.sidebarID]
        if !isSidebarCollapsed { ids.append(Self.sidebarDividerID) }
        if detailSplit == nil || !isSidebarCollapsed { ids.append(Self.titleID) }
        if detailSplit != nil, !pageActions.isEmpty { ids.append(.flexibleSpace) }
        ids += pageActions.map { pageID($0.id) }
        if detailSplit != nil { ids.append(Self.detailDividerID) }
        if detailSplit != nil { ids += detailActions.map { pageID($0.id) } }
        if runPresentation == .plan { ids += [Self.runID, Self.resumeID] }
        if detailSplit != nil, modesGroup != nil || followsLatest != nil {
            if runPresentation == .stop { ids += [Self.stopID, .space] }
            if modesGroup != nil { ids.append(Self.detailID) }
            if followsLatest != nil {
                if modesGroup != nil { ids.append(.space) }
                ids.append(Self.followLatestID)
            }
        } else if runPresentation == .stop {
            ids += [.space, Self.stopID]
        }
        ids.append(.flexibleSpace)
        return ids
    }

    private func updateTitleWidth() {
        titleWidth?.constant = detailSplit == nil || pageActions.count < 2 ? 140 : 80
        titleField.invalidateIntrinsicContentSize()
    }

    private func pageID(_ id: String) -> NSToolbarItem.Identifier { .init("AutoMAA.PageAction.\(id)") }

    private func updatePageItem(_ action: WorkspaceToolbarAction) {
        let id = pageID(action.id)
        let item: NSToolbarItem
        if let existing = pageItems[id] {
            item = existing
        } else if action.menu != nil {
            let menu = NSMenuToolbarItem(itemIdentifier: id)
            menu.showsIndicator = action.symbol == "plus"
            item = menu
            pageItems[id] = item
        } else {
            item = NSToolbarItem(itemIdentifier: id)
            pageItems[id] = item
        }
        item.label = action.title
        item.toolTip = action.title
        if pageSymbols[id] != action.symbol {
            item.image = symbol(action.symbol, action.title)
            pageSymbols[id] = action.symbol
        }
        item.isBordered = true
        item.autovalidates = false
        item.isEnabled = action.isEnabled
        if let entries = action.menu, let menu = item as? NSMenuToolbarItem {
            menu.menu = makeMenu(entries)
        } else {
            let target = actionTargets[action.id] ?? WorkspaceToolbarTarget(action.handler)
            target.handler = action.handler
            actionTargets[action.id] = target
            item.target = target
            item.action = #selector(WorkspaceToolbarTarget.invokeToolbarAction(_:))
        }
    }

    private func makeMenu(_ entries: [WorkspaceToolbarMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator: menu.addItem(.separator())
            case let .action(title, enabled, handler):
                let target = WorkspaceToolbarTarget(handler)
                let item = NSMenuItem(title: title, action: #selector(WorkspaceToolbarTarget.invokeToolbarAction(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = target
                item.isEnabled = enabled
                menu.addItem(item)
            }
        }
        return menu
    }

    private func updateModes(_ modes: WorkspaceToolbarModes?) {
        let changed = self.modes?.options.map(\.symbol) != modes?.options.map(\.symbol)
        self.modes = modes
        guard let modes else { modesGroup = nil; return }
        if modesGroup == nil || changed {
            let group = NSToolbarItemGroup(itemIdentifier: Self.detailID,
                images: modes.options.map { symbol($0.symbol, $0.title) }, selectionMode: .selectOne,
                labels: modes.options.map(\.title), target: self, action: #selector(selectMode(_:)))
            configure(group)
            group.label = "详情内容"
            group.visibilityPriority = .high
            modesGroup = group
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.detailID }) {
                toolbar.removeItem(at: index)
            }
        }
        if let group = modesGroup {
            for (index, option) in modes.options.enumerated() {
                updateSegment(group, index: index, enabled: true, help: option.help)
            }
            group.selectedIndex = modes.selectedIndex
        }
    }

    private func configure(_ group: NSToolbarItemGroup) {
        group.controlRepresentation = .expanded
        group.isBordered = true
        group.autovalidates = false
        for item in group.subitems { item.autovalidates = false }
    }

    private func updateSegment(_ group: NSToolbarItemGroup, index: Int, enabled: Bool, help: String, label: String? = nil) {
        let item = group.subitems[index]
        if let label, item.label != label {
            item.label = label
            item.image?.accessibilityDescription = label
        }
        item.isEnabled = enabled
        item.toolTip = help
        if let control = group.view as? NSSegmentedControl {
            control.setEnabled(enabled, forSegment: index)
            control.setToolTip(help, forSegment: index)
        }
    }

    @objc private func performRunControl(_ sender: Any?) {
        guard let model else { return }
        let index = (sender as? NSToolbarItemGroup)?.selectedIndex
            ?? (sender as? NSSegmentedControl)?.selectedSegment ?? runGroup.selectedIndex
        if index == 0 {
            WorkspaceRunControlState(model: model).stopWorkflow(in: model)
        } else if index == 1, WorkspaceRunControlState(model: model).canStart {
            model.runSelectedPlan()
        }
    }

    @objc private func stopCurrentOperation(_ sender: Any?) {
        guard let model else { return }
        WorkspaceRunControlState(model: model).stopWorkflow(in: model)
    }

    @objc private func resumeLastRun(_ sender: Any?) {
        if let resumeTarget { model?.resume(resumeTarget) }
    }

    @objc private func selectMode(_ sender: Any?) {
        guard let modes else { return }
        let index = (sender as? NSToolbarItemGroup)?.selectedIndex
            ?? (sender as? NSSegmentedControl)?.selectedSegment ?? modesGroup?.selectedIndex ?? -1
        guard modes.options.indices.contains(index) else { return }
        modes.select(index)
    }

    private func updateFollowLatest(isOn: Bool) {
        followLatestItem.setSelected(isOn, at: 0)
        followLatestItem.menuFormRepresentation?.state = isOn ? .on : .off
        let help = isOn ? "关闭跟随最新，停在当前位置" : "开启跟随最新，滚动到最新日志"
        followLatestItem.toolTip = help
        updateSegment(followLatestItem, index: 0, enabled: true, help: help)
    }

    @objc private func toggleFollowLatest(_ sender: Any?) {
        guard let followsLatest else { return }
        let next = !followsLatest.wrappedValue
        followsLatest.wrappedValue = next
        updateFollowLatest(isOn: next)
    }

    private func symbol(_ name: String, _ title: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
    }

    private func reconcileItems() {
        guard window != nil else { return }
        let desired = itemIdentifiers
        for index in toolbar.items.indices.reversed() where !desired.contains(toolbar.items[index].itemIdentifier) {
            toolbar.removeItem(at: index)
        }
        for (index, id) in desired.enumerated() {
            if index < toolbar.items.count, toolbar.items[index].itemIdentifier == id { continue }
            if let old = toolbar.items.indices.dropFirst(index).first(where: { toolbar.items[$0].itemIdentifier == id }) {
                toolbar.removeItem(at: old)
            }
            toolbar.insertItem(withItemIdentifier: id, at: index)
        }
        while toolbar.items.count > desired.count {
            toolbar.removeItem(at: toolbar.items.count - 1)
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { itemIdentifiers }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { itemIdentifiers }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.sidebarDividerID, let splitController {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: splitController.splitView, dividerIndex: 0)
        }
        if id == Self.detailDividerID, let detailSplit {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: detailSplit, dividerIndex: 0)
        }
        if id == Self.runID { return runGroup }
        if id == Self.resumeID { return resumeItem }
        if id == Self.stopID { return stopItem }
        if id == Self.detailID { return modesGroup }
        if id == Self.followLatestID { return followLatestItem }
        if let item = pageItems[id] { return item }
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.sidebarID:
            item.label = "切换边栏"
            item.toolTip = "显示或隐藏边栏（⌃⌘S）"
            item.image = symbol("sidebar.left", "切换边栏")
            item.isBordered = true
            item.target = splitController
            item.action = #selector(NSSplitViewController.toggleSidebar(_:))
            item.isNavigational = true
            item.visibilityPriority = .high
        case Self.titleID:
            item.label = "当前页面"
            item.view = titleField
        default: return nil
        }
        return item
    }
}
