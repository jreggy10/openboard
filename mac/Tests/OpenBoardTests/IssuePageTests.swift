import AppKit
import OpenBoardCore
import XCTest
@testable import OpenBoard

/// The issue page: where opening and Back lead, sub-issues, comments, and what its notes show.
final class IssuePageTests: XCTestCase {
    @MainActor private func makeModel() throws -> (AppModel, ProjectStore, [Project], () -> Void) {
        let store = try ProjectStore.open(path: ":memory:")
        let projects = [try store.createProject(name: "One"), try store.createProject(name: "Two")]
        let suite = "OpenBoard-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(store: store, storePath: ":memory:", defaults: defaults)
        return (model, store, projects, { defaults.removePersistentDomain(forName: suite) })
    }

    private func add(_ title: String, to project: Project, in store: ProjectStore) throws -> TaskItem {
        let lane = try XCTUnwrap(store.lanes(projectId: project.id).first { $0.status == .todo })
        return try store.createTask(laneId: lane.id, title: title, atTop: false)
    }

    @MainActor func testBackReturnsToWhereTheIssueWasOpened() throws {
        let (model, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        let first = try add("First", to: projects[0], in: store)
        let second = try add("Second", to: projects[0], in: store)
        model.go(to: .allIssues)
        model.reload()

        model.openIssue(first)
        XCTAssertTrue(model.isIssuePageOpen)
        XCTAssertFalse(model.showsInspector, "the page takes the panel's place")
        model.follow(second)
        XCTAssertEqual(model.selectedTaskID, second.id)
        model.closeIssue()
        XCTAssertEqual(model.selectedTaskID, first.id, "Back goes to the issue the link was on")
        XCTAssertTrue(model.isIssuePageOpen)
        model.closeIssue()
        XCTAssertFalse(model.isIssuePageOpen)
        XCTAssertNil(model.selectedTaskID)
        XCTAssertEqual(model.destination, .allIssues)

        model.selectedTaskID = first.id
        model.openIssue(first)
        model.closeIssue()
        XCTAssertEqual(model.selectedTaskID, first.id, "opened from the panel, the panel comes back")
        XCTAssertTrue(model.showsInspector)
    }

    @MainActor func testTheSidebarAndDeletingLeaveThePage() throws {
        let (model, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        let first = try add("First", to: projects[0], in: store)
        let other = try add("Other", to: projects[1], in: store)
        model.destination = .project(projects[0].id)
        model.projectTab = .workItems
        model.reload()

        model.openIssue(first)
        model.destination = .project(projects[0].id)
        XCTAssertFalse(model.isIssuePageOpen, "the page's own project, picked again, shows its board")

        model.openIssue(first)
        model.follow(other)
        XCTAssertEqual(model.destination, .project(projects[1].id), "a link into another project opens there")
        XCTAssertTrue(model.isIssuePageOpen)
        model.closeIssue()
        XCTAssertEqual(model.selectedTaskID, first.id)
        XCTAssertEqual(model.destination, .project(projects[0].id))

        model.archiveTask(first)
        XCTAssertFalse(model.isIssuePageOpen, "an archived issue has no page")
    }

    @MainActor func testSubIssues() throws {
        let (model, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        let parent = try add("Parent", to: projects[0], in: store)
        model.destination = .project(projects[0].id)
        model.reload()
        XCTAssertTrue(model.addSubIssue(titled: "Child", to: parent))
        let child = try XCTUnwrap(model.subIssues(of: parent).first)
        XCTAssertEqual(child.title, "Child")
        XCTAssertEqual(child.status, .todo)
        XCTAssertEqual(model.parent(of: child)?.id, parent.id)
        model.removeFromParent(child)
        XCTAssertEqual(model.subIssues(of: parent), [])
        XCTAssertNotNil(model.findTask(byID: child.id), "removed from its parent, not deleted")
    }

    @MainActor func testComments() throws {
        let (model, store, projects, cleanup) = try makeModel()
        defer { cleanup() }
        let task = try add("Task", to: projects[0], in: store)
        model.destination = .project(projects[0].id)
        model.reload()
        model.commentDrafts[task.id] = "  \n"
        model.sendComment(on: task)
        XCTAssertEqual(model.comments(on: task), [], "an empty one isn't sent")
        model.commentDrafts[task.id] = "Looks **good**"
        model.sendComment(on: task)
        XCTAssertNil(model.commentDrafts[task.id])
        let comment = try XCTUnwrap(model.comments(on: task).first)
        XCTAssertEqual(comment.body, "Looks **good**")
        XCTAssertEqual(comment.author, "")
        model.edit(comment, to: "Done")
        XCTAssertEqual(model.comments(on: task).first?.body, "Done")
        XCTAssertNotNil(model.comments(on: task).first?.editedAt)
        model.delete(comment)
        XCTAssertEqual(model.comments(on: task), [])
        XCTAssertNil(model.errorMessage)
    }

    // MARK: Notes

    @MainActor func testSections() {
        let text = "Intro\n+++ Details\nInside\n+++\nAfter\n+++ Never closed\nText" as NSString
        let sections = MarkdownSection.all(in: text)
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(text.substring(with: sections[0].header), "+++ Details")
        XCTAssertEqual(text.substring(with: sections[0].range), "+++ Details\nInside\n+++")
        XCTAssertEqual(MarkdownSection.all(in: "```\n+++ Code\nx\n+++\n```" as NSString).count, 0)

        func hidden(_ part: String, active: NSRange? = nil, open: Set<Int> = []) -> Bool {
            let storage = NSTextStorage(string: text as String)
            MarkdownStyler.style(storage, active: active, openSections: open)
            return storage.attribute(.markdownHidden, at: text.range(of: part).location, effectiveRange: nil) != nil
        }
        XCTAssertTrue(hidden("Inside"), "folded until opened")
        XCTAssertFalse(hidden("Inside", open: [0]))
        XCTAssertFalse(hidden("Inside", active: NSRange(location: text.range(of: "Inside").location, length: 0)),
                       "the caret is never in text that can't be seen")
        XCTAssertFalse(hidden("After"))
        XCTAssertFalse(hidden("Never"))
    }

    @MainActor func testImageLines() {
        XCTAssertEqual(MarkdownImages.key(in: "![shot](attachments/abc.png)"), "abc.png")
        XCTAssertNil(MarkdownImages.key(in: "![shot](https://example.com/a.png)"), "nothing is loaded from the web")
        XCTAssertNil(MarkdownImages.key(in: "![shot](attachments/../store.sqlite)"))
        XCTAssertNil(MarkdownImages.key(in: "![shot](attachments/..)"))
        XCTAssertNil(MarkdownImages.key(in: "See ![shot](attachments/abc.png)"))
    }

    @MainActor func testLinksInAngleBrackets() {
        let text = "See [the page](<https://example.com/a b>) now"
        let storage = NSTextStorage(string: text)
        MarkdownStyler.style(storage, active: nil)
        let at = (text as NSString).range(of: "the page").location
        XCTAssertNotNil(storage.attribute(.link, at: at, effectiveRange: nil))
        XCTAssertNotNil(storage.attribute(.markdownHidden, at: (text as NSString).range(of: "example").location, effectiveRange: nil))
    }
}
