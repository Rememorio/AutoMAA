import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Infrast facility order")
struct InfrastFacilityListTests {
    @Test func reordersQueueFacilitiesWithoutMovingHiddenPreferences() {
        var config = InfrastConfiguration()
        config.mode = .queueRotation
        config.facilities = [.dorm, .reception, .processing, .manufacturing, .trading]
        config.moveEnabledFacilities(from: IndexSet(integer: 2), to: 0)
        #expect(config.facilities == [.dorm, .trading, .processing, .reception, .manufacturing])
    }

    @Test func duplicateFacilityCanMoveOrBeRemovedIndividually() {
        var config = InfrastConfiguration()
        config.mode = .customSchedule
        config.facilities = [.reception, .trading, .reception, .processing]
        config.moveEnabledFacilities(from: IndexSet(integer: 2), to: 4)
        #expect(config.facilities == [.reception, .trading, .processing, .reception])
        config.removeEnabledFacility(.reception, at: 3)
        #expect(config.facilities == [.reception, .trading, .processing])
    }

    @Test func regularShiftKeepsItsSavedOrder() {
        var config = InfrastConfiguration.fullShift
        let original = config.facilities
        config.moveEnabledFacilities(from: IndexSet(integer: 1), to: 0)
        #expect(config.facilities == original)
    }
}
