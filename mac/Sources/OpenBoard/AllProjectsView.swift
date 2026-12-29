import OpenBoardCore
import SwiftUI

enum ProjectSort: String {
    /// The sidebar's order.
    case manual
    case name, status, progress, open, overdue, nextDue
}

/// How far along a project is, worked out from its work items; nothing is stored.
enum ProjectStanding: Int {
    case inProgress, planned, done, empty

    init(_ tasks: [TaskItem]) {
        if tasks.isEmpty {
            self = .empty
        } else if tasks.contains(where: { $0.status == .doing }) {
            self = .inProgress
        } else {
            self = tasks.allSatisfy { $0.status == .done } ? .done : .planned
        }
    }

    var title: String {
        switch self {
        case .inProgress: "In Progress"
        case .planned: "Planned"
        case .done: "Done"
        case .empty: "No issues"
        }
    }

    var status: TaskStatus {
        switch self {
        case .inProgress: .doing
        case .planned: .todo
        case .done: .done
        case .empty: .backlog
        }
    }
}

/// A project's line in the table.
struct ProjectSummary: Identifiable {
    let project: Project
    let standing: ProjectStanding
    let progress: TaskProgress
    let overdue: Int
    /// The earliest due date of an unfinished work item, past ones included.
    let nextDue: String?

    var id: String { project.id }
    var open: Int { progress.total - progress.done }

    init(project: Project, tasks: [TaskItem]) {
        self.project = project
        standing = ProjectStanding(tasks)
        progress = TaskProgress(tasks)
        let dates = tasks.filter { $0.status != .done }.compactMap(\.dueDate)
        overdue = dates.count(where: Day.isOverdue)
        nextDue = dates.min()
    }

    /// Sorted by `sort`; equal ones keep the sidebar's order either way round.
    static func sorted(_ rows: [ProjectSummary], by sort: ProjectSort, reversed: Bool) -> [ProjectSummary] {
        guard sort != .manual else { return rows }
        func compare(_ a: ProjectSummary, _ b: ProjectSummary) -> ComparisonResult {
            func order<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult {
                x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
            }
            return switch sort {
            case .manual: .orderedSame
            case .name: a.project.name.localizedCaseInsensitiveCompare(b.project.name)
            case .status: order(a.standing.rawValue, b.standing.rawValue)
            case .progress: order(b.progress.fraction, a.progress.fraction)
            case .open: order(b.open, a.open)
            case .overdue: order(b.overdue, a.overdue)
            case .nextDue: order(a.nextDue ?? "~", b.nextDue ?? "~")
            }
        }
        return rows.enumerated().sorted { a, b in
            let result = compare(a.element, b.element)
            if result == .orderedSame { return a.offset < b.offset }
            return result == (reversed ? .orderedDescending : .orderedAscending)
        }
        .map(\.element)
    }
}

/// Every project in one table, like Linear's projects page. A click on a column sorts by it, a second
/// turns it around, a third goes back to the sidebar's order.
struct AllProjectsView: View {
    let model: AppModel
    @AppStorage(SettingKey.projectsSort) private var sort: ProjectSort = .manual
    @AppStorage(SettingKey.projectsSortReversed) private var isReversed = false

    private var rows: [ProjectSummary] {
        let tasks = Dictionary(grouping: model.tasks, by: \.projectId)
        let rows = model.projects.map { ProjectSummary(project: $0, tasks: tasks[$0.id] ?? []) }
        return ProjectSummary.sorted(rows, by: sort, reversed: isReversed)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Projects").font(.title3.weight(.semibold))
                Text("\(model.projects.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Manage Projects…") { model.isManagingProjects = true }
                    .glassButton()
                Button("New Project") { model.beginNewProject() }
                    .glassButton(prominent: true)
                    .help("New Project (⇧⌘N)")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            if model.projects.isEmpty {
                ContentUnavailableView("No Projects Yet", systemImage: "square.stack.3d.up",
                                       description: Text("Create a project, or import data with File > Import."))
                    .frame(maxHeight: .infinity)
            } else {
                titles
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { ProjectSummaryRow(model: model, summary: $0) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var titles: some View {
        HStack(spacing: ProjectColumns.spacing) {
            title("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
            title("Status", .status).frame(width: ProjectColumns.status, alignment: .leading)
            title("Progress", .progress).frame(width: ProjectColumns.progress, alignment: .leading)
            title("Open", .open).frame(width: ProjectColumns.count, alignment: .trailing)
            title("Overdue", .overdue).frame(width: ProjectColumns.count, alignment: .trailing)
            title("Next due", .nextDue).frame(width: ProjectColumns.due, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .frame(height: 32)
    }

    private func title(_ text: String, _ column: ProjectSort) -> some View {
        Button {
            if sort != column {
                (sort, isReversed) = (column, false)
            } else if !isReversed {
                isReversed = true
            } else {
                (sort, isReversed) = (.manual, false)
            }
        } label: {
            HStack(spacing: 3) {
                Text(text)
                if sort == column {
                    Image(systemName: isReversed ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(sort == column ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(text.lowercased())")
    }
}

private enum ProjectColumns {
    static let spacing: CGFloat = 16
    static let status: CGFloat = 110
    static let progress: CGFloat = 140
    static let count: CGFloat = 64
    static let due: CGFloat = 110
}

private struct ProjectSummaryRow: View {
    let model: AppModel
    let summary: ProjectSummary
    @ViewState private var isHovered = false
    @Environment(\.look) private var look

    var body: some View {
        let project = summary.project
        HStack(spacing: ProjectColumns.spacing) {
            HStack(spacing: 8) {
                ProjectTile(icon: project.icon, size: 20)
                Text(project.name).lineLimit(1)
                Text(project.key)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                StatusIcon(status: summary.standing.status)
                Text(summary.standing.title).foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(width: ProjectColumns.status, alignment: .leading)
            HStack(spacing: 8) {
                ProgressBar(fraction: summary.progress.fraction)
                Text(summary.progress.percent)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            .frame(width: ProjectColumns.progress)
            Text("\(summary.open)")
                .foregroundStyle(summary.open == 0 ? .tertiary : .primary)
                .frame(width: ProjectColumns.count, alignment: .trailing)
            Text("\(summary.overdue)")
                .foregroundStyle(summary.overdue == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.red))
                .frame(width: ProjectColumns.count, alignment: .trailing)
            Group {
                if let due = summary.nextDue { DueChip(dueDate: due, isDone: false) } else { Color.clear }
            }
            .frame(width: ProjectColumns.due, alignment: .leading)
        }
        .monospacedDigit()
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered ? look.rowHover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.pager.show(project.id, model: model) }
        .onHover { isHovered = $0 }
        .contextMenu { ProjectMenu(model: model, project: project) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { model.pager.show(project.id, model: model) }
    }
}
