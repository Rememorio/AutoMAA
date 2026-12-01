import AutoMAAKit
import Testing
@testable import AutoMAA

@Suite("Plan task configuration summaries")
struct PlanTaskSummaryTests {
    @Test func recommendedSettingsIgnoreRetainedCustomValues() {
        var plan = AutomationPlan(name: "测试")
        plan.fight.stageStrategy = .fixed
        plan.fight.stage = "1-7"
        plan.fight.times = 99
        plan.fight.stone = 2
        plan.recruit.times = 0
        plan.recruit.expedite = true
        plan.recruit.preserveTags = []
        plan.infrast.mode = .customSchedule
        plan.mall.visitFriends = false
        plan.mall.shopping = false
        plan.mall.creditFight = true
        plan.award.dailyWeekly = false
        plan.award.mail = true
        plan.fight.usesCustomSettings = false
        plan.recruit.usesCustomSettings = false
        plan.infrast.usesCustomSettings = false
        plan.mall.usesCustomSettings = false
        plan.award.usesCustomSettings = false

        #expect(plan.summary(for: .fight) == "跟随游戏 · 自然理智")
        #expect(plan.summary(for: .recruit) == "最多 4 次 · 保留支援机械")
        #expect(plan.summary(for: .infrast) == "完整换班 · 全部设施")
        #expect(plan.summary(for: .mall) == "访问好友 · 购物")
        #expect(plan.summary(for: .award) == "日常与周常")
        plan.fight.weeklyAnnihilation.enabled = true
        #expect(plan.summary(for: .fight) == "优先剿灭 · 跟随常规关卡 · 自然理智")
    }

    @Test func fightShowsConfiguredTargetsAndCount() {
        var plan = AutomationPlan(name: "测试")
        plan.fight.stageStrategy = .fixed
        #expect(plan.summary(for: .fight) == "未选关卡 · 自然理智")
        plan.fight.stage = " 1-7 "
        plan.fight.times = 1
        #expect(plan.summary(for: .fight) == "1-7 · 最多 1 次")
        plan.fight.weeklyAnnihilation.enabled = true
        plan.fight.times = 9_999
        #expect(plan.summary(for: .fight) == "优先剿灭 · 1-7 · 最多 9999 次")
        plan.fight.weeklyAnnihilation.enabled = false
        plan.fight.stage = FightStagePreset.lungmenDowntown.rawValue
        plan.fight.times = nil
        #expect(plan.summary(for: .fight) == "龙门市区 · 自然理智")
        plan.fight.stageStrategy = .rememberedRegular
        #expect(plan.summary(for: .fight) == "跟随常规关卡 · 自然理智")
    }

    @Test func fightWithNoCountReflectsActiveResourceOptions() {
        var plan = AutomationPlan(name: "测试")
        plan.fight.stone = 0
        plan.fight.medicine = 0
        #expect(plan.summary(for: .fight) == "跟随游戏 · 自然理智")
        plan.fight.medicineExpireDays = 2
        #expect(plan.summary(for: .fight) == "跟随游戏 · 可用理智药")
        plan.fight.stone = 1
        #expect(plan.summary(for: .fight) == "跟随游戏 · 可用药和源石")
        plan.fight.medicineExpireDays = nil
        #expect(plan.summary(for: .fight) == "跟随游戏 · 可用源石")
    }

    @Test func recruitmentRespectsZeroAndCustomSettings() {
        var plan = AutomationPlan(name: "测试")
        plan.recruit.times = 0
        plan.recruit.expedite = true
        #expect(plan.summary(for: .recruit) == "仅领取已完成的招募")
        plan.recruit.expedite = false
        plan.recruit.times = 12
        plan.recruit.preserveTags = []
        #expect(plan.summary(for: .recruit) == "最多 12 次")
        plan.recruit.preserveTags = ["支援机械", "支援"]
        #expect(plan.summary(for: .recruit) == "最多 12 次 · 保留 2 个标签")
        plan.recruit.expedite = true
        #expect(plan.summary(for: .recruit) == "最多 12 次 · 使用加急许可")
    }

    @Test func baseSummaryMatchesTheActiveMode() {
        var plan = AutomationPlan.lightRoutine
        plan.infrast.facilities = [.reception, .control]
        #expect(plan.summary(for: .infrast) == "一键轮换 · 2 处设施")
        plan.infrast.mode = .customSchedule
        plan.infrast.customSchedulePlanIndex = 2
        #expect(plan.summary(for: .infrast) == "自定义排班 · 方案 2")
        plan.infrast.mode = .fullShift
        plan.infrast.facilities = []
        #expect(plan.summary(for: .infrast) == "完整换班 · 未选设施")
    }

    @Test func mallAndRewardsFollowTheSelectedActions() {
        var plan = AutomationPlan.lightRoutine
        plan.mall.visitFriends = false
        plan.mall.shopping = false
        #expect(plan.summary(for: .mall) == "领取信用")
        plan.mall.creditFight = true
        #expect(plan.summary(for: .mall) == "信用作战")
        plan.award.dailyWeekly = false
        #expect(plan.summary(for: .award) == "未选奖励")
        plan.award.mail = true
        plan.award.freeRecruit = true
        #expect(plan.summary(for: .award) == "邮件、免费单抽")
        plan.award.mining = true
        #expect(plan.summary(for: .award) == "邮件、免费单抽等 3 项")
    }
}
