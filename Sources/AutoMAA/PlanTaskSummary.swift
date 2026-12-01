import AutoMAAKit
import Foundation

extension AutomationPlan {
    func summary(for task: TaskKind) -> String {
        switch task {
        case .fight: fight.taskSummary
        case .recruit: recruit.taskSummary
        case .infrast: infrast.taskSummary
        case .mall: mall.taskSummary
        case .award: award.taskSummary
        }
    }
}

private extension FightConfiguration {
    var taskSummary: String {
        var parts = weeklyAnnihilation.enabled ? ["优先剿灭", regularStageSummary] : [regularStageSummary]
        if usesCustomSettings, let times {
            parts.append(times > 0 ? "最多 \(times) 次" : "次数需大于 0")
        } else if let resourceSummary {
            parts.append(resourceSummary)
        } else {
            parts.append("自然理智")
        }
        return parts.joined(separator: " · ")
    }

    var regularStageSummary: String {
        if usesCustomSettings, stageStrategy == .fixed {
            let target = stage.trimmingCharacters(in: .whitespacesAndNewlines)
            if target.isEmpty { return "未选关卡" }
            if FightStagePolicy.isAnnihilation(target) { return FightStagePreset(rawValue: target)?.title ?? target }
            return target
        }
        return FightStagePolicy.requiresExplicitRegularStage(in: self) ? "跟随常规关卡" : "跟随游戏"
    }

    var resourceSummary: String? {
        guard usesCustomSettings else { return nil }
        let usesMedicine = (medicine ?? 0) > 0 || (medicineExpireDays ?? 0) > 0
        if (stone ?? 0) > 0 { return usesMedicine ? "可用药和源石" : "可用源石" }
        return usesMedicine ? "可用理智药" : nil
    }
}

private extension RecruitConfiguration {
    var taskSummary: String {
        if effectiveTimes == 0 { return "仅领取已完成的招募" }
        let count = "最多 \(effectiveTimes) 次"
        guard usesCustomSettings else { return "\(count) · 保留支援机械" }
        if expedite { return "\(count) · 使用加急许可" }
        switch preserveTags.count {
        case 0: return count
        case 1: return "\(count) · 保留\(preserveTags[0])"
        default: return "\(count) · 保留 \(preserveTags.count) 个标签"
        }
    }
}

private extension InfrastConfiguration {
    var taskSummary: String {
        let mode = effectiveMode
        if mode == .customSchedule { return "\(mode.title) · 方案 \(customSchedulePlanIndex)" }
        let action = mode == .collectOnly ? "一键轮换" : mode.title
        if !usesCustomSettings || Set(facilities) == Set(InfrastFacility.allCases) {
            return "\(action) · 全部设施"
        }
        return facilities.isEmpty ? "\(action) · 未选设施" : "\(action) · \(facilities.count) 处设施"
    }
}

private extension MallConfiguration {
    var taskSummary: String {
        guard usesCustomSettings else { return "访问好友 · 购物" }
        var actions: [String] = []
        if visitFriends { actions.append("访问好友") }
        if shopping { actions.append("购物") }
        if creditFight { actions.append("信用作战") }
        return actions.isEmpty ? "领取信用" : actions.joined(separator: " · ")
    }
}

private extension AwardConfiguration {
    var taskSummary: String {
        guard usesCustomSettings else { return "日常与周常" }
        var rewards: [String] = []
        if dailyWeekly { rewards.append("日常与周常") }
        if mail { rewards.append("邮件") }
        if freeRecruit { rewards.append("免费单抽") }
        if orundum { rewards.append("幸运墙 / 签到") }
        if mining { rewards.append("限时采矿") }
        if specialAccess { rewards.append("活动赠送") }
        guard !rewards.isEmpty else { return "未选奖励" }
        let firstTwo = rewards.prefix(2).joined(separator: "、")
        return rewards.count > 2 ? "\(firstTwo)等 \(rewards.count) 项" : firstTwo
    }
}
