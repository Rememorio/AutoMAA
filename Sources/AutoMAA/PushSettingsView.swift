import AutoMAAKit
import SwiftUI

struct PushSettingsRow: View {
    let provider: PushProvider
    @EnvironmentObject private var model: AppModel
    @State private var editing = false
    @State private var last: PushDelivery?

    private var settings: PushSettings? { model.configuration.notifications[provider] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SettingsToggleRow(title: "推送到\(provider.destination)", detail: "通过机器人发送运行摘要和重要提醒。", isOn: Binding(
                    get: { settings?.enabled == true },
                    set: { enabled in
                        guard var current = settings else { editing = true; return }
                        current.enabled = enabled
                        _ = model.savePushSettings(current, for: provider)
                    }
                ))
                .disabled(model.isWorkflowRunning)
                Spacer()
                ActionTextButton(title: settings == nil ? "配置机器人…" : "编辑机器人…",
                                 symbol: settings == nil ? "plus" : "pencil", tint: .maaAccent) { editing = true }
            }
            if let last, settings?.enabled == true {
                HStack(spacing: 5) {
                    if let failure = last.failure {
                        Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else {
                        Text("上次推送成功")
                    }
                    Text(last.date, format: .dateTime.month().day().hour().minute())
                        .monospacedDigit().fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.leading, 20)
            }
        }
        .sheet(isPresented: $editing) {
            PushEditor(provider: provider, settings: settings)
                .environmentObject(model)
                .focusedSceneValue(\.operationCommandScope, .unavailable)
        }
        .task(id: settings) {
            last = nil
            guard let settings, settings.enabled else { return }
            while !Task.isCancelled {
                last = PushDelivery.last(in: model.directories, provider: provider, for: settings)
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }
}

private struct PushEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let provider: PushProvider
    let settings: PushSettings?
    @State private var values: PushCredentials = [:]
    @State private var events: Set<PushEvent>
    @State private var replacing = false
    @State private var busy = false
    @State private var tested = false
    @State private var error: String?
    @State private var confirmDelete = false

    init(provider: PushProvider, settings: PushSettings?) {
        self.provider = provider
        self.settings = settings
        _events = State(initialValue: settings?.events ?? PushEvent.defaults)
    }

    private var needsCredentials: Bool { settings == nil || replacing }
    private var readOnly: Bool { busy || model.isWorkflowRunning }
    private var saveTitle: String {
        if settings == nil { return "发送测试并开启" }
        return replacing ? "发送测试并保存" : "保存"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(provider.name).font(.headline)
                Spacer()
                if model.isWorkflowRunning {
                    Text("运行中只读").font(.caption).foregroundStyle(.secondary)
                }
                ActionTextButton(title: "配置指南", symbol: "arrow.up.right.square",
                                 help: "打开\(provider.name)使用指南") {
                    NSWorkspace.shared.open(provider.guide)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let error {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        }
                        credentials
                        Divider()
                        subscriptions
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(22)
                    .id("form")
                    .disabled(readOnly)
                }
                .onChange(of: error) { _, value in
                    if value != nil { reader.scrollTo("form", anchor: .top) }
                }
            }
            Divider()
            HStack(spacing: 12) {
                if settings != nil {
                    ActionIconButton(title: "移除机器人", symbol: "trash", tint: .red) { confirmDelete = true }
                        .disabled(readOnly)
                }
                Spacer()
                Button { dismiss() } label: { Text(model.isWorkflowRunning ? "关闭" : "取消").frame(minWidth: 54) }
                    .keyboardShortcut(.cancelAction).disabled(busy)
                Button { apply() } label: {
                    Text(saveTitle).frame(minWidth: 58)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(.maaAction)
                .disabled(readOnly || events.isEmpty)
            }
            .padding(.horizontal, 22).padding(.vertical, 15)
        }
        .frame(width: 510, height: needsCredentials ? 460 : 396)
        .tint(.maaAccent)
        .interactiveDismissDisabled(busy)
        .onChange(of: values) { resetFeedback() }
        .onChange(of: replacing) { resetFeedback() }
        .confirmationDialog("移除\(provider.name)？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("移除", role: .destructive) { apply(remove: true) }
            Button("取消", role: .cancel) {}
        } message: { Text("停止推送并删除本机保存的机器人凭据。") }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeading(title: "连接\(provider.destination)")
                Spacer()
                if settings != nil {
                    ActionTextButton(title: replacing ? "使用已保存的凭据" : "更换凭据", symbol: "arrow.triangle.2.circlepath") {
                        replacing.toggle()
                        values.removeAll()
                    }
                }
            }
            if needsCredentials {
                Text(provider.instructions)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(provider.fields) { field in
                    EditorFieldRow(title: field.title) {
                        SecureField(field.prompt, text: Binding(
                            get: { values[field.id] ?? "" },
                            set: { values[field.id] = $0 }
                        ))
                        .accessibilityLabel(field.title)
                    }
                }
                Text("将向群里发送一张测试卡，成功后保存。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("使用本机钥匙串中保存的凭据", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if !needsCredentials {
                    ActionTextButton(title: "发送测试消息", symbol: "paperplane", tint: .maaAccent) { test() }
                }
                if busy { ProgressView().controlSize(.small) }
                if tested {
                    Label("\(provider.name)已接受测试消息", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("若钥匙串询问，请为 AutoMAARunner 选择“始终允许”。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var subscriptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "推送内容")
            Grid(alignment: .leading, horizontalSpacing: 36, verticalSpacing: 10) {
                GridRow {
                    event(.completed, "运行完成")
                    event(.failure, "部分完成或失败")
                }
                GridRow {
                    event(.attention, "需要人工处理")
                    event(.recruitment, "高星或特殊公招")
                }
                GridRow { event(.started, "运行开始") }
            }
            if events.isEmpty {
                Text("请至少选择一项推送内容。").foregroundStyle(.orange).font(.caption)
            }
            Text("群成员可看到账号序号、服务器、任务结果、关卡、掉落和预计理智。公招单独提醒。不发送自定义名称、截图或日志。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func event(_ id: PushEvent, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { events.contains(id) }, set: {
            if $0 { events.insert(id) } else { events.remove(id) }
        })).toggleStyle(.checkbox)
    }

    private func resetFeedback() {
        tested = false
        error = nil
    }

    private func test() {
        guard let settings else { return }
        perform {
            try await PushService(provider: provider, runner: model.runnerExecutableURL, credentialID: settings.credentialID).test()
            tested = true
        }
    }

    private func apply(remove: Bool = false) {
        perform {
            let draft = needsCredentials && !remove ? values : nil
            try await model.applyPushSettings(for: provider, previous: settings, credentials: draft,
                                              events: events, remove: remove)
            dismiss()
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !readOnly else { return }
        resetFeedback()
        busy = true
        Task {
            defer { busy = false }
            do { try await action() }
            catch let failure as PushError { error = failure.message }
            catch { self.error = "保存失败，请检查配置目录或稍后重试。" }
        }
    }
}
