import OpenBoardCore
import SwiftUI

enum IssueScope: String, CaseIterable, Identifiable {
    case active, backlog, all

    var id: Self { self }

    var title: String {
        switch self {
        case .active: "Active"
        case .backlog: "Backlog"
        case .all: "All"
        }
    }

    func contains(_ status: TaskStatus) -> Bool {
        switch self {
        case .active: status == .todo || status == .doing
        case .backlog: status == .backlog
        case .all: true
        }
    }
}

enum IssueGrouping: String, CaseIterable, Identifiable {
    case status, project, priority, dueDate

    var id: Self { self }

    var title: String {
        switch self {
        case .status: "Status"
        case .project: "Project"
        case .priority: "Priority"
        case .dueDate: "Due date"
        }
    }
}

/// A titled run of work items in All Issues.
struct IssueGroup: Identifiable {
    enum Icon {
        case status(TaskStatus), project(String), priority(Priority), symbol(String)
    }

    let id: String
    let title: String
    let icon: Icon
    let tasks: [TaskItem]
}

extension AppModel {
    /// The work items of every project that pass the filters of All Issues, in groups. Lanes of one
    /// type and name are one group whichever project they are in.
    func issueGroups(scope: IssueScope, by grouping: IssueGrouping) -> [IssueGroup] {
        let shown = tasks.filter { scope.contains($0.status) && matchesIssueFilters($0) }.sorted(by: Self.issueOrder)
        switch grouping {
        case .status:
            let laneNames = Dictionary(uniqueKeysWithValues: projects.flatMap { lanes(forProject: $0.id) }.map { ($0.id, $0.name) })
            let groups = Dictionary(grouping: shown) { "\($0.status)/\((laneNames[$0.laneId] ?? "").lowercased())" }
            // Work under way first, then what's next, like Linear. Among lanes of a type, the default one leads.
            let order: [TaskStatus] = [.doing, .todo, .backlog, .done]
            return groups.map { key, tasks in
                IssueGroup(id: key, title: laneNames[tasks[0].laneId] ?? tasks[0].status.title,
                           icon: .status(tasks[0].status), tasks: tasks)
            }
            .sorted {
                let (a, b) = ($0.tasks[0].status, $1.tasks[0].status)
                return a == b ? $0.title.lowercased() < $1.title.lowercased()
                    : order.firstIndex(of: a) ?? 0 < order.firstIndex(of: b) ?? 0
            }
        case .project:
            let groups = Dictionary(grouping: shown, by: \.projectId)
            return projects.compactMap { project in
                groups[project.id].map {
                    IssueGroup(id: project.id, title: project.name, icon: .project(project.icon), tasks: $0)
                }
            }
        case .priority:
            let groups = Dictionary(grouping: shown, by: \.priority)
            return Priority.all.compactMap { priority in
                groups[priority].map {
                    IssueGroup(id: "\(priority)", title: priority.title, icon: .priority(priority), tasks: $0)
                }
            }
        case .dueDate:
            let (today, week) = (Day.today, Day.string(daysFromToday: 7))
            let titles = ["Overdue", "Today", "Next 7 days", "Later", "No due date", "Done"]
            let symbols = ["exclamationmark.circle", "sun.max", "calendar", "calendar.badge.clock", "minus.circle", "checkmark.circle"]
            let groups = Dictionary(grouping: shown) { task -> Int in
                guard task.status != .done else { return 5 }
                guard let due = task.dueDate else { return 4 }
                return due < today ? 0 : due == today ? 1 : due <= week ? 2 : 3
            }
            return titles.indices.compactMap { index in
                groups[index].map {
                    IssueGroup(id: titles[index], title: titles[index], icon: .symbol(symbols[index]), tasks: $0)
                }
            }
        }
    }

    private func matchesIssueFilters(_ task: TaskItem) -> Bool {
        guard matchesFilters(task) else { return false }
        if !projectFilter.isEmpty, !projectFilter.contains(task.projectId) { return false }
        if showsOverdueOnly, task.status == .done || !(task.dueDate.map(Day.isOverdue) ?? false) { return false }
        if !labelNameFilter.isEmpty {
            return labels(of: task).contains { labelNameFilter.contains($0.name.lowercased()) }
        }
        return true
    }

    /// Priority, then due date, then the newest; finished ones by when they were finished.
    static func issueOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        if a.status == .done, b.status == .done { return (a.completedAt ?? 0) > (b.completedAt ?? 0) }
        if a.priority != b.priority {
            return (Priority.all.firstIndex(of: a.priority) ?? 0) < (Priority.all.firstIndex(of: b.priority) ?? 0)
        }
        // A digit sorts before "~", so no due date comes last.
        let (dueA, dueB) = (a.dueDate ?? "~", b.dueDate ?? "~")
        return dueA == dueB ? a.createdAt > b.createdAt : dueA < dueB
    }

    /// Every label name in use across projects, once, by name.
    var labelNames: [String] {
        var names: [String: String] = [:]
        for label in projects.flatMap({ labels(forProject: $0.id) }) where names[label.name.lowercased()] == nil {
            names[label.name.lowercased()] = label.name
        }
        return names.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

/// Every project's work items in one list, like Linear's issues page.
struct AllIssuesView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.issuesScope) private var scope: IssueScope = .active
    @AppStorage(SettingKey.issuesGrouping) private var grouping: IssueGrouping = .status
    @ViewState private var folded: Set<String> = []
    @Environment(\.look) private var look

    var body: some View {
        let groups = model.issueGroups(scope: scope, by: grouping)
        VStack(spacing: 0) {
            header(count: groups.reduce(0) { $0 + $1.tasks.count })
            Divider()
            if groups.isEmpty {
                ContentUnavailableView {
                    Label(model.hasActiveFilters ? "No Matching Issues" : "No Issues", systemImage: "checklist")
                } description: {
                    Text(model.hasActiveFilters ? "No work items match the filters." : "Work items from every project show here.")
                } actions: {
                    if model.hasActiveFilters {
                        Button("Clear Filters") { model.clearFilters() }.glassButton()
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                list(groups)
            }
        }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 12) {
            Text("Issues").font(.title3.weight(.semibold))
            GlassTabs(selection: $scope, options: IssueScope.allCases.map { ($0, $0.title) })
                .frame(width: 230)
            Text("\(count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            if model.hasActiveFilters {
                Button("Clear Filters") { model.clearFilters() }
                    .glassButton()
                    .controlSize(.small)
            }
            Spacer()
            filterMenu
            Menu {
                Picker("Group by", selection: $grouping) {
                    ForEach(IssueGrouping.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(grouping.title, systemImage: "square.3.layers.3d")
            }
            .glassMenu()
            .help("Group by")
            Button("Add work item") { model.beginNewTask() }
                .glassButton(prominent: true)
                .help("Add work item (⌘N)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var filterMenu: some View {
        Menu {
            Menu("Project") {
                ForEach(model.projects, id: \.id) { Toggle($0.name, isOn: membership(\.projectFilter, $0.id)) }
            }
            Menu("Priority") {
                ForEach(Priority.all, id: \.self) { Toggle($0.title, isOn: membership(\.priorityFilter, $0)) }
            }
            Menu("Type") {
                ForEach(TaskKind.all, id: \.self) { Toggle($0.title, isOn: membership(\.kindFilter, $0)) }
            }
            Menu("Label") {
                ForEach(model.labelNames, id: \.self) {
                    Toggle($0, isOn: membership(\.labelNameFilter, $0.lowercased()))
                }
            }
            .disabled(model.labelNames.isEmpty)
            Toggle("Overdue", isOn: $model.showsOverdueOnly)
            Divider()
            Button("Clear Filters") { model.clearFilters() }
                .disabled(!model.hasActiveFilters)
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease")
                .foregroundStyle(model.hasActiveFilters ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .glassMenu()
        .help("Filter work items")
    }

    private func list(_ groups: [IssueGroup]) -> some View {
        List(selection: $model.selectedTaskID) {
            ForEach(groups) { group in
                Section {
                    if !folded.contains(group.id) {
                        ForEach(group.tasks, id: \.id) { task in
                            WorkItemRow(model: model, task: task, showsProject: grouping != .project, isEditable: true)
                                .tag(task.id)
                                .contextMenu { TaskMenu(model: model, task: task) }
                        }
                    }
                } header: {
                    groupHeader(group)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(UnpinnedListHeaders())
        .onDeleteCommand {
            if let task = model.selectedTask { model.requestDelete(task) }
        }
    }

    private func groupHeader(_ group: IssueGroup) -> some View {
        Button {
            if folded.contains(group.id) { folded.remove(group.id) } else { folded.insert(group.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(folded.contains(group.id) ? 0 : 90))
                switch group.icon {
                case .status(let status): StatusIcon(status: status)
                case .project(let icon): ProjectTile(icon: icon, size: 18)
                case .priority(let priority): PriorityIcon(priority: priority)
                case .symbol(let name): Image(systemName: name).foregroundStyle(.secondary)
                }
                Text(group.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text("\(group.tasks.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(look.groupHeader))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(folded.contains(group.id) ? "Show \(group.title)" : "Hide \(group.title)")
    }

    private func membership<Value: Hashable>(
        _ keyPath: ReferenceWritableKeyPath<AppModel, Set<Value>>, _ value: Value
    ) -> Binding<Bool> {
        Binding(
            get: { model[keyPath: keyPath].contains(value) },
            set: { if $0 { model[keyPath: keyPath].insert(value) } else { model[keyPath: keyPath].remove(value) } }
        )
    }
}
