import SwiftUI

struct SidebarOperationStatus: View {
    @EnvironmentObject private var model: AppModel
    @State private var isHovered = false

    var body: some View {
        Button {
            model.showCurrentActivity()
        } label: {
            statusLabel
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(destination) · \(model.activeStatusMessage)")
        .accessibilityLabel("当前运行：\(identity)，\(stage)")
        .accessibilityValue(progressDescription)
        .accessibilityHint(destination)
    }

    private var destination: String {
        model.isMAAMaintenanceRunning ? "查看 MAA 环境维护" : "查看当前运行记录"
    }

    private var statusLabel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(identity)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                if progress == nil {
                    ProgressView().controlSize(.mini)
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                }
                Text(stage).lineLimit(1)
                Spacer(minLength: 0)
                if let progress {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .frame(minHeight: 14)
            Group {
                if let progress {
                    ProgressView(value: progress).progressViewStyle(.linear)
                        .tint(.maaAccent)
                        .accessibilityHidden(true)
                } else {
                    Color.clear
                }
            }
            .frame(height: 4)
        }
        .padding(8)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0), in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var identity: String {
        if let id = model.activePlanID {
            return model.configuration.plans.first { $0.id == id }?.displayName ?? "运行中的方案"
        }
        return model.isExternalRunActive ? "后台任务" : "MAA 维护"
    }

    private var stage: String {
        if model.isCancellingRun { return model.isMAAMaintenanceRunning ? "正在取消维护并清理" : "正在安全停止" }
        if model.isExternalRunActive && !model.canCancelRun { return "等待后台任务身份确认" }
        if model.activePhase == .updating && !model.isMAAMaintenanceRunning { return "同步方案识别资源" }
        if model.activePhase == .switchingAccount { return model.activeStatusMessage }
        return model.activePhase.displayName
    }

    private var progress: Double? {
        guard !model.isCancellingRun else { return nil }
        if model.isMAAMaintenanceRunning {
            return model.maaUpdateActivity?.progress?.download?.fractionCompleted
        }
        let value = model.activeProgress
        return value.isFinite && value > 0 ? min(value, 1) : nil
    }

    private var progressDescription: String {
        guard let progress else { return "进度未确定" }
        return progress.formatted(.percent.precision(.fractionLength(0)))
    }
}
