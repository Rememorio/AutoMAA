import AutoMAAKit
import SwiftUI

struct InfrastFacilityList: View {
    @Binding var config: InfrastConfiguration
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 23

    var body: some View {
        let enabled = config.effectiveFacilities
        let disabled = config.mode.availableFacilities.filter { !enabled.contains($0) }
        let sectionCount = (enabled.isEmpty ? 0 : 1) + (disabled.isEmpty ? 0 : 1)
        return List {
            if !enabled.isEmpty {
                Section("已启用设施") {
                    ForEach(enabled.indices, id: \.self) { index in
                        enabledRow(enabled, at: index)
                    }
                    .onMove(perform: moveHandler)
                }
            }
            if !disabled.isEmpty {
                Section("未启用设施") {
                    ForEach(disabled) { facility in facilityToggle(facility) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, rowHeight)
        .frame(height: CGFloat(enabled.count + disabled.count + sectionCount) * (rowHeight + 2) + 10)
        .accessibilityLabel("基建设施")
    }

    private var moveHandler: ((IndexSet, Int) -> Void)? {
        guard config.mode != .fullShift, config.effectiveFacilities.count > 1 else { return nil }
        return { config.moveEnabledFacilities(from: $0, to: $1) }
    }

    @ViewBuilder
    private func enabledRow(_ enabled: [InfrastFacility], at index: Int) -> some View {
        let toggle = facilityToggle(enabled[index], at: index)
        if moveHandler != nil {
            toggle
                .contextMenu {
                    Button("上移") { move(index, by: -1) }.disabled(index == 0)
                    Button("下移") { move(index, by: 1) }.disabled(index == enabled.count - 1)
                }
                .accessibilityActions {
                    if index > 0 { Button("上移") { move(index, by: -1) } }
                    if index + 1 < enabled.count { Button("下移") { move(index, by: 1) } }
                }
        } else {
            toggle
        }
    }

    private func facilityToggle(_ facility: InfrastFacility, at index: Int? = nil) -> some View {
        Toggle(facility.title, isOn: Binding {
            config.facilities.contains(facility)
        } set: { enabled in
            if enabled {
                if !config.facilities.contains(facility) { config.facilities.append(facility) }
            } else if let index {
                config.removeEnabledFacility(facility, at: index)
            }
        })
        .toggleStyle(.checkbox)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }

    private func move(_ index: Int, by offset: Int) {
        config.moveEnabledFacilities(from: IndexSet(integer: index), to: offset < 0 ? index - 1 : index + 2)
    }
}

extension InfrastConfiguration {
    private var enabledFacilitySlots: [Int] {
        facilities.indices.filter { mode.availableFacilities.contains(facilities[$0]) }
    }

    mutating func removeEnabledFacility(_ facility: InfrastFacility, at index: Int) {
        let slots = enabledFacilitySlots
        guard slots.indices.contains(index), facilities[slots[index]] == facility else { return }
        facilities.remove(at: slots[index])
    }

    mutating func moveEnabledFacilities(from source: IndexSet, to destination: Int) {
        var ordered = effectiveFacilities
        guard usesCustomSettings, mode != .fullShift, !source.isEmpty,
              source.allSatisfy(ordered.indices.contains), (0...ordered.count).contains(destination) else { return }
        ordered.move(fromOffsets: source, toOffset: destination)
        // Keep facilities hidden by the current mode in their saved positions.
        for (index, facility) in zip(enabledFacilitySlots, ordered) { facilities[index] = facility }
    }
}
