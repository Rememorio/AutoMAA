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

        #expect(plan.summary(for: .fight) == "当前/上次关卡 · 自然理智")
        #expect(plan.summary(for: .recruit) == "最多 4 次 · 保留支援机械")
        #expect(plan.summary(for: .infrast) == "常规模式 · 心情阈值 30%")
        #expect(plan.summary(for: .mall) == "访问好友 · 信用购物")
        #expect(plan.summary(for: .award) == "日常和周常")
        plan.fight.weeklyAnnihilation.enabled = true
        #expect(plan.summary(for: .fight) == "优先剿灭 · 沿用常规关卡 · 自然理智")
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
        #expect(plan.summary(for: .fight) == "沿用常规关卡 · 自然理智")
    }

    @Test func fightWithNoCountReflectsActiveResourceOptions() {
        var plan = AutomationPlan(name: "测试")
        plan.fight.stone = 0
        plan.fight.medicine = 0
        #expect(plan.summary(for: .fight) == "当前/上次关卡 · 自然理智")
        plan.fight.medicineExpireDays = 2
        #expect(plan.summary(for: .fight) == "当前/上次关卡 · 用临期药")
        plan.fight.stone = 1
        #expect(plan.summary(for: .fight) == "允许碎石 · 当前/上次关卡 · 用临期药")
        plan.fight.times = 5
        plan.fight.stage = "1-7"
        plan.fight.stageStrategy = .fixed
        #expect(plan.summary(for: .fight) == "允许碎石 · 1-7 · 用临期药 · 最多 5 次")
        plan.fight.weeklyAnnihilation.enabled = true
        #expect(plan.summary(for: .fight).hasPrefix("常规作战允许碎石 · 优先剿灭 · 1-7"))
        plan.fight.weeklyAnnihilation.enabled = false
        plan.fight.stageStrategy = .gameCurrentOrLast
        plan.fight.times = nil
        plan.fight.medicineExpireDays = nil
        #expect(plan.summary(for: .fight) == "允许碎石 · 当前/上次关卡")
    }

    @Test func recruitmentRespectsZeroAndCustomSettings() {
        var plan = AutomationPlan(name: "测试")
        plan.recruit.times = 0
        plan.recruit.expedite = true
        #expect(plan.summary(for: .recruit) == "只领已招到的干员")
        plan.recruit.expedite = false
        plan.recruit.times = 12
        plan.recruit.preserveTags = []
        #expect(plan.summary(for: .recruit) == "最多 12 次")
        plan.recruit.preserveTags = ["支援机械", "支援"]
        #expect(plan.summary(for: .recruit) == "最多 12 次 · 保留 2 个标签")
        plan.recruit.expedite = true
        #expect(plan.summary(for: .recruit) == "最多 12 次 · 自动使用加急许可")
    }

    @Test func baseSummaryMatchesTheActiveMode() {
        var plan = AutomationPlan.lightRoutine
        #expect(plan.summary(for: .infrast) == "队列轮换 · 无人机加速订单")
        plan.infrast.facilities = [.reception, .control]
        #expect(plan.summary(for: .infrast) == "队列轮换")
        plan.infrast.mode = .customSchedule
        plan.infrast.customSchedulePlanIndex = 2
        #expect(plan.summary(for: .infrast) == "未选排班文件")
        plan.infrast.customSchedulePath = "schedule.json"
        #expect(plan.summary(for: .infrast) == "自定义基建配置")
        #expect(plan.summary(for: .infrast, scheduleShiftName: "夜班") == "自定义基建配置 · 夜班")
        plan.infrast.mode = .fullShift
        plan.infrast.threshold = 0.29
        #expect(plan.summary(for: .infrast) == "常规模式 · 心情阈值 29%")
        plan.infrast.facilities = []
        #expect(plan.summary(for: .infrast) == "常规模式 · 未选设施")
    }

    @Test func mallAndRewardsFollowTheSelectedActions() {
        var plan = AutomationPlan.lightRoutine
        plan.mall.visitFriends = false
        plan.mall.shopping = false
        #expect(plan.summary(for: .mall) == "领取信用")
        plan.mall.creditFight = true
        #expect(plan.summary(for: .mall) == "借助战赚信用")
        plan.mall.visitFriends = true
        plan.mall.shopping = true
        #expect(plan.summary(for: .mall) == "借助战赚信用 · 访问好友 · 信用购物")
        plan.award.freeRecruit = true
        plan.award.mail = true
        #expect(plan.summary(for: .award) == "免费单抽、日常和周常、邮件")
        plan.award.freeRecruit = false
        plan.award.mail = false
        plan.award.dailyWeekly = false
        #expect(plan.summary(for: .award) == "未选奖励")
        plan.award.mail = true
        plan.award.freeRecruit = true
        #expect(plan.summary(for: .award) == "免费单抽、邮件")
        plan.award.mining = true
        #expect(plan.summary(for: .award) == "免费单抽、邮件、限时采矿")
        plan.award.orundum = true
        plan.award.specialAccess = true
        #expect(plan.summary(for: .award) == "免费单抽、邮件、幸运墙合成玉、限时采矿、周年庆月卡")
    }
}
