import AutoMAAKit
import Foundation

extension AutomationPlan {
    func summary(for task: TaskKind, scheduleShiftName: String? = nil) -> String {
        switch task {
        case .fight: fight.taskSummary
        case .recruit: recruit.taskSummary
        case .infrast: infrast.taskSummary(shiftName: scheduleShiftName)
        case .mall: mall.taskSummary
        case .award: award.taskSummary
        }
    }
}

extension FightConfiguration {
    private var allowsStone: Bool { usesCustomSettings && (stone ?? 0) > 0 }
    private var allowsMedicine: Bool { usesCustomSettings && (medicine ?? 0) > 0 }
    private var allowsExpiringMedicine: Bool { usesCustomSettings && (medicineExpireDays ?? 0) > 0 }

    var newRoundGuidance: String {
        guard enabled, usesCustomSettings else { return "" }
        var limits: [String] = []
        if times != nil { limits.append("作战次数") }
        if allowsMedicine { limits.append("理智药额度") }
        if allowsStone { limits.append("源石额度") }
        var text = limits.isEmpty ? "" : "重新计算\(limits.joined(separator: "、"))。"
        if allowsExpiringMedicine { text += "允许使用临期理智药。" }
        return text
    }

    fileprivate var taskSummary: String {
        var parts: [String] = []
        let limit = usesCustomSettings ? times : nil
        if allowsStone { parts.append(weeklyAnnihilation.enabled ? "常规作战允许碎石" : "允许碎石") }
        if weeklyAnnihilation.enabled { parts.append("优先剿灭") }
        parts.append(regularStageSummary)

        if allowsMedicine {
            parts.append("吃理智药")
        } else if allowsExpiringMedicine {
            parts.append("用临期药")
        } else if !allowsStone && limit == nil {
            parts.append("自然理智")
        }
        if let limit {
            parts.append(limit > 0 ? "最多 \(limit) 次" : "次数需大于 0")
        }
        return parts.joined(separator: " · ")
    }

    private var regularStageSummary: String {
        if usesCustomSettings, stageStrategy == .fixed {
            let target = stage.trimmingCharacters(in: .whitespacesAndNewlines)
            if target.isEmpty { return "未选关卡" }
            if FightStagePolicy.isAnnihilation(target) { return FightStagePreset(rawValue: target)?.title ?? target }
            return target
        }
        return FightStagePolicy.requiresExplicitRegularStage(in: self) ? "沿用常规关卡" : "当前/上次关卡"
    }
}

private extension RecruitConfiguration {
    var taskSummary: String {
        if effectiveTimes == 0 { return "只领已招到的干员" }
        let count = "最多 \(effectiveTimes) 次"
        guard usesCustomSettings else { return "\(count) · 保留支援机械" }
        if expedite { return "\(count) · 自动使用加急许可" }
        switch preserveTags.count {
        case 0: return count
        case 1: return "\(count) · 保留\(preserveTags[0])"
        default: return "\(count) · 保留 \(preserveTags.count) 个标签"
        }
    }
}

private extension InfrastConfiguration {
    func taskSummary(shiftName: String?) -> String {
        let mode = effectiveMode
        switch mode {
        case .fullShift:
            guard !effectiveFacilities.isEmpty else { return "\(mode.title) · 未选设施" }
            let mood = usesCustomSettings ? threshold : Self.maaDefaultThreshold
            return "\(mode.title) · 心情阈值 \(mood.formatted(.percent.precision(.fractionLength(0))))"
        case .customSchedule:
            guard !customSchedulePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "未选排班文件" }
            return shiftName.map { "\(mode.title) · \($0)" } ?? mode.title
        case .queueRotation:
            guard let action = effectiveDrones.summary else { return mode.title }
            return "\(mode.title) · \(action)"
        }
    }
}

private extension DroneUsage {
    var summary: String? {
        switch self {
        case .notUse: nil
        case .money: "无人机加速订单"
        case .syntheticJade: "无人机加速合成玉订单"
        case .combatRecord: "无人机加速作战记录"
        case .pureGold: "无人机加速赤金"
        case .originStone: "无人机加速源石碎片"
        case .chip: "无人机加速芯片"
        }
    }
}

private extension MallConfiguration {
    var taskSummary: String {
        guard usesCustomSettings else { return "访问好友 · 信用购物" }
        var actions: [String] = []
        if creditFight { actions.append("借助战赚信用") }
        if visitFriends { actions.append("访问好友") }
        if shopping { actions.append("信用购物") }
        return actions.isEmpty ? "领取信用" : actions.joined(separator: " · ")
    }
}

private extension AwardConfiguration {
    var taskSummary: String {
        guard usesCustomSettings else { return "日常和周常" }
        var rewards: [String] = []
        if freeRecruit { rewards.append("免费单抽") }
        if dailyWeekly { rewards.append("日常和周常") }
        if mail { rewards.append("邮件") }
        if orundum { rewards.append("幸运墙合成玉") }
        if mining { rewards.append("限时采矿") }
        if specialAccess { rewards.append("周年庆月卡") }
        guard !rewards.isEmpty else { return "未选奖励" }
        return rewards.joined(separator: "、")
    }
}
