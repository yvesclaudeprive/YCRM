import XCTest
@testable import PipedriveKit

final class FeedChangesTests: XCTestCase {
    func item(_ id: Int, day: String?, time: String? = nil, score: Double? = nil) -> ActivityItem {
        let activity = Activity(id: id, subject: "Relancer", type: "task", dueDate: day, dueTime: time,
                                dealID: score == nil ? nil : id, personID: nil, orgID: nil, done: false)
        let deal = score.map { DealSummary(id: id, title: "", orgID: nil, personID: nil, score: $0) }
        return ActivityItem(activity: activity, organizationName: nil, person: nil, deal: deal)
    }

    func testCountsRescheduledRemovedAndAddedAlerts() {
        let before = [item(1, day: "2026-12-10"), item(2, day: "2026-12-11", time: "09:00:00"),
                      item(3, day: "2026-12-12"), item(4, day: "2026-12-14")]
        let after = [item(1, day: "2026-12-10"), item(2, day: "2026-12-11", time: "15:00:00"),
                     item(4, day: "2026-12-18"), item(5, day: "2026-12-14"), item(6, day: "2026-12-15")]
        let changes = FeedChanges(before: before, after: after)
        XCTAssertEqual(changes.rescheduled, 2, "heure changée (2) et jour changé (4)")
        XCTAssertEqual(changes.removed, 1)
        XCTAssertEqual(changes.added, 2)
        XCTAssertEqual(changes.summary, "2 dates changées, 1 alerte en moins, 2 nouvelles alertes")
    }

    func testNothingChanged() {
        let list = [item(1, day: "2026-12-10", time: "14:30:00", score: 40)]
        let same = [item(1, day: "2026-12-10", time: "14:30", score: 55)]
        let changes = FeedChanges(before: list, after: same)
        XCTAssertEqual(changes.summary, "rien n'a changé", "même heure écrite autrement ; le score ne compte pas")
        XCTAssertEqual(FeedChanges(before: [item(1, day: "2026-12-10")], after: [item(1, day: "2026-12-11")]).summary,
                       "1 date changée")
        XCTAssertEqual(FeedChanges(before: [item(1, day: "2026-12-10")], after: []).summary, "1 alerte en moins")
        XCTAssertEqual(FeedChanges(before: [], after: [item(1, day: "2026-12-10")]).summary, "1 nouvelle alerte")
    }

    func testListPositionIncludesScore() {
        XCTAssertEqual(ListPosition(item(1, day: "2026-12-10", time: "09:00:00", score: 40)),
                       ListPosition(item(1, day: "2026-12-10", time: "09:00", score: 40)))
        XCTAssertNotEqual(ListPosition(item(1, day: "2026-12-10", score: 40)),
                          ListPosition(item(1, day: "2026-12-10", score: 60)), "score changé : la carte a bougé")
        XCTAssertNotEqual(ListPosition(item(1, day: "2026-12-10")), ListPosition(item(1, day: "2026-12-11")))
    }
}
