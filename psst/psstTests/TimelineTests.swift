//
//  TimelineTests.swift
//  psstTests
//

import Foundation
import Testing
@testable import psst

struct TimelineTests {
    @Test func activeTaskIsDueAfterItsRemainingTime() {
        let active = makeTask("Active", status: .active, estimate: minutes(30), activeTime: minutes(10))
        let next = makeTask("Next", estimate: minutes(15))
        let timeline = makeState(session: [active, next]).timeline(now: now)

        #expect(timeline.slots[active.id] == Timeline.Slot(start: active.startedAt, due: now + minutes(20)))
        #expect(timeline.slots[next.id] == Timeline.Slot(start: now + minutes(20), due: now + minutes(35)))
        #expect(timeline.end == now + minutes(35))
    }

    @Test func timesAfterAnUnknownEstimateStayUnknown() {
        let active = makeTask("Active", status: .active, estimate: minutes(30))
        let unknown = makeTask("No estimate")
        let after = makeTask("After", estimate: minutes(10))
        let timeline = makeState(session: [active, unknown, after]).timeline(now: now)

        #expect(timeline.slots[unknown.id] == Timeline.Slot(start: now + minutes(30), due: nil))
        #expect(timeline.slots[after.id] == Timeline.Slot(start: nil, due: nil))
        #expect(timeline.end == nil)
        #expect(timeline.earliestEnd == now + minutes(40))   // what the budget nudge uses
    }

    @Test func activeTaskWithoutEstimateHidesEveryLaterTime() {
        let active = makeTask("Active", status: .active)
        let next = makeTask("Next", estimate: minutes(15))
        let timeline = makeState(session: [active, next]).timeline(now: now)

        #expect(timeline.slots[active.id]?.due == nil)
        #expect(timeline.slots[next.id] == Timeline.Slot(start: nil, due: nil))
        #expect(timeline.end == nil)
        #expect(timeline.earliestEnd == now + minutes(15))
    }

    @Test func overdueTaskStartsTheNextOneNow() {
        let active = makeTask("Active", status: .active, estimate: minutes(10), activeTime: minutes(15))
        let next = makeTask("Next", estimate: minutes(5))
        let timeline = makeState(session: [active, next]).timeline(now: now)

        #expect(timeline.slots[active.id]?.due == now - minutes(5))
        #expect(timeline.slots[next.id] == Timeline.Slot(start: now, due: now + minutes(5)))
    }

    @Test func withNothingActiveTheFirstTaskStartsNow() {
        let first = makeTask("First", estimate: minutes(20))
        let timeline = makeState(session: [first]).timeline(now: now)
        #expect(timeline.slots[first.id] == Timeline.Slot(start: now, due: now + minutes(20)))
    }

    @Test func emptyPlanEndsNow() {
        let timeline = AppState().timeline(now: now)
        #expect(timeline.slots.isEmpty)
        #expect(timeline.end == now)
        #expect(timeline.earliestEnd == now)
    }
}
