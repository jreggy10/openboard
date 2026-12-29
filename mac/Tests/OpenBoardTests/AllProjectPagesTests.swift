import OpenBoardCore
import XCTest
@testable import OpenBoard

/// What All Issues and Projects show: groups across projects, filters by name, and sorting.
final class AllProjectPagesTests: XCTestCase {
    @MainActor private func makeModel() throws -> (AppModel, ProjectStore, [Project], () -> Void) {
        let store = try ProjectStore.open(path: ":memory:")
        let projects = [try store.createProject(name: "Beta"), try store.createProject(name: "alpha")]
        let suite = "OpenBoard-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(store: store, storePath: ":memory:", defaults: defaults)
        return (model, store, projects, { defaults.removePersistentDomain(forName: suite) })
    }

    @discardableResult
    private func add(_ title: String, to project: Project, _ status: TaskStatus, in store: ProjectStore) throws -> TaskItem {
        let lane = try XCTUnwrap(store.lanes(projectId: project.id).first { $0.status == status })
        return try store.createTask(laneId: lane.id, title: title, atTop: false)
    }

    @MainActor func testStatusGroupsJoinProjects() throws {
        let (model, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        try add("One", to: projects[0], .todo, in: store)
        try add("Two", to: projects[1], .todo, in: store)
        try add("Three", to: projects[1], .doing, in: store)
        try add("Later", to: projects[0], .backlog, in: store)
        model.go(to: .allIssues)
        model.reload()

        let active = model.issueGroups(scope: .active, by: .status)
        XCTAssertEqual(active.map { $0.tasks.count }, [1, 2], "work under way first, then one To Do group for both projects")
        XCTAssertEqual(model.issueGroups(scope: .backlog, by: .status).flatMap(\.tasks).map(\.title), ["Later"])
        XCTAssertEqual(model.issueGroups(scope: .all, by: .project).map(\.title), ["Beta", "alpha"])
        XCTAssertEqual(model.openCounts[projects[1].id], 2)

        model.projectFilter = [projects[0].id]
        XCTAssertEqual(Set(model.issueGroups(scope: .all, by: .status).flatMap(\.tasks).map(\.title)), ["One", "Later"])
        model.clearFilters()
        XCTAssertEqual(model.issueGroups(scope: .all, by: .status).flatMap(\.tasks).count, 4)
    }

    @MainActor func testProjectSummaryAndSorting() throws {
        let (_, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        let done = try add("Done", to: projects[0], .done, in: store)
        let doing = try add("Doing", to: projects[1], .doing, in: store)
        let todo = try add("Todo", to: projects[1], .todo, in: store)
        let rows = [
            ProjectSummary(project: projects[0], tasks: [done]),
            ProjectSummary(project: projects[1], tasks: [doing, todo]),
        ]
        XCTAssertEqual(rows.map(\.standing), [.done, .inProgress])
        XCTAssertEqual(rows.map(\.open), [0, 2])
        XCTAssertEqual(ProjectStanding([todo]), .planned)
        XCTAssertEqual(ProjectStanding([]), .empty)

        func names(_ sort: ProjectSort, reversed: Bool = false) -> [String] {
            ProjectSummary.sorted(rows, by: sort, reversed: reversed).map(\.project.name)
        }
        XCTAssertEqual(names(.manual), ["Beta", "alpha"])
        XCTAssertEqual(names(.name), ["alpha", "Beta"])
        XCTAssertEqual(names(.name, reversed: true), ["Beta", "alpha"])
        XCTAssertEqual(names(.open), ["alpha", "Beta"], "most open first")
        XCTAssertEqual(names(.overdue, reversed: true), ["Beta", "alpha"], "equal ones keep their order")
    }
}
