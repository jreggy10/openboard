import OpenBoardCore
import SwiftUI

enum IssuePageField {
    case comment, subIssue
}

extension AppModel {
    /// Fills the page with `task` (⌘O). From another issue's page, Back returns to that one.
    func openIssue(_ task: TaskItem, focus: IssuePageField? = nil) {
        if isIssuePageOpen {
            if let selectedTaskID, selectedTaskID != task.id { issueTrail.append(selectedTaskID) }
        } else {
            issueCameFromPanel = showsInspector && selectedTaskID == task.id
        }
        showIssue(task)
        issuePageFocus = focus
    }

    private func showIssue(_ task: TaskItem) {
        let trail = issueTrail
        // One the page underneath doesn't have (a link into another project): that page follows it.
        if !tasks.contains(where: { $0.id == task.id }) {
            issueCameFromPanel = false
            destination = .project(task.projectId)
        }
        guard tasks.contains(where: { $0.id == task.id }) else { return }
        selectedTaskID = task.id
        isIssuePageOpen = true
        issueTrail = trail
    }

    /// Back: to the issue this one was reached from, or to the page underneath.
    func closeIssue() {
        while let id = issueTrail.popLast() {
            if let task = findTask(byID: id), task.archivedAt == nil {
                showIssue(task)
                return
            }
        }
        isIssuePageOpen = false
        if !issueCameFromPanel { selectedTaskID = nil }
    }

    /// Opens a linked item the way this one shows: on the page, or beside the board.
    func follow(_ task: TaskItem) {
        if isIssuePageOpen { openIssue(task) } else { open(task) }
    }

    /// Where attached files are, for showing images in notes.
    var attachmentsFolder: URL? {
        storePath.hasPrefix("/")
            ? URL(fileURLWithPath: storePath).deletingLastPathComponent().appending(path: "attachments") : nil
    }

    // MARK: Sub-issues

    func subIssues(of task: TaskItem) -> [TaskItem] {
        _ = storeRevision
        return attempt { try store.subtasks(taskId: task.id) } ?? []
    }

    func parent(of task: TaskItem) -> TaskItem? {
        task.parentId.flatMap(findTask(byID:))
    }

    /// Adds a sub-issue in the project's first To Do lane.
    @discardableResult
    func addSubIssue(titled title: String, to parent: TaskItem) -> Bool {
        let lanes = lanes(forProject: parent.projectId)
        guard let lane = lanes.first(where: { $0.status == .todo }) ?? lanes.first,
              var child = attempt({ try store.createTask(laneId: lane.id, title: title, atTop: newTasksGoOnTop) })
        else { return false }
        child.parentId = parent.id
        attempt { try store.updateTask(task: child) }
        reloadTasks()
        return true
    }

    func removeFromParent(_ task: TaskItem) {
        var edited = task
        edited.parentId = nil
        attempt { try store.updateTaskFrom(base: task, edited: edited) }
        reloadTasks()
    }

    // MARK: Comments

    func comments(on task: TaskItem) -> [Comment] {
        _ = storeRevision
        return attempt { try store.comments(taskId: task.id) } ?? []
    }

    /// Saves the comment being written on `task`. An empty one stays a draft.
    func sendComment(on task: TaskItem) {
        let text = (commentDrafts[task.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, attempt({ try store.addComment(taskId: task.id, body: text) }) != nil else { return }
        commentDrafts[task.id] = nil
        reloadTasks()
    }

    func edit(_ comment: Comment, to text: String) {
        attempt { try store.editComment(id: comment.id, body: text) }
        reloadTasks()
    }

    func delete(_ comment: Comment) {
        attempt { try store.deleteComment(id: comment.id) }
        reloadTasks()
    }
}

/// A work item as a page that reads like a document, laid out like Linear's: where it is along the top,
/// title and notes down the middle, its properties in a column on the right, then sub-issues, resources
/// (links, commit, files), and everything that happened to it.
struct IssuePage: View {
    let model: AppModel
    let task: TaskItem
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(look.hairline).frame(height: 1)
            TaskDetailView(model: model, task: task, isPage: true)
        }
        .onExitCommand { model.closeIssue() }
        // The list or board underneath had the keyboard: its keys shouldn't act on what can't be seen.
        .onAppear { if model.issuePageFocus == nil { NSApp.keyWindow?.makeFirstResponder(nil) } }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Button { model.closeIssue() } label: { Image(systemName: "chevron.backward") }
                .glassButton(circle: true)
                .controlSize(.small)
                .help("Back (Escape)")
                .accessibilityLabel("Back")
            if let project = model.project(of: task) {
                Button {
                    model.destination = .project(project.id)
                    model.projectTab = .workItems
                } label: {
                    HStack(spacing: 6) {
                        ProjectTile(icon: project.icon, size: 16)
                        Text(project.name).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(project.name)")
                Image(systemName: "chevron.forward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Text(model.identifier(of: task))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            Text(task.title)
                .lineLimit(1)
                .truncationMode(.tail)
            let isPinned = model.isPinned(.task, task.id, in: task.projectId)
            Button {
                if isPinned { model.unpin(.task, task.id) } else { model.pin(.task, task.id) }
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
            }
            .glassButton(circle: true)
            .controlSize(.small)
            .help(isPinned ? "Unpin from Sidebar" : "Pin to Sidebar")
            Menu {
                TaskMenu(model: model, task: task)
            } label: {
                Image(systemName: "ellipsis")
            }
            .glassMenu(circle: true)
            .controlSize(.small)
            .help("More")
            .accessibilityLabel("More")
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14)
        .frame(height: 46)
    }
}

// MARK: The page's layout of a work item

extension TaskDetailView {
    private static let pageTitleFont = NSFont.systemFont(ofSize: 24, weight: .bold)
    private static let columnWidth: CGFloat = 210
    /// Below this the properties go above the notes instead of beside them.
    private static let twoColumnWidth: CGFloat = 720

    var pageDetails: some View {
        ScrollView {
            Group {
                if pageWidth >= Self.twoColumnWidth {
                    HStack(alignment: .top, spacing: 48) {
                        document
                            .frame(maxWidth: 760, alignment: .leading)
                        properties
                            .frame(width: Self.columnWidth)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 40)
                } else {
                    document
                        .padding(.horizontal, 24)
                }
            }
            .padding(.top, 36)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
            .id(Self.top)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.tint, lineWidth: 2)
                .padding(4)
                .opacity(isDropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { TaskAttachmentsSection.attach($0, to: task.id, model: model) }
        .onChange(of: task.id) { isLinkingCommit = false }
    }

    private var document: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let parent = model.parent(of: task) {
                Button { model.openIssue(parent) } label: {
                    HStack(spacing: 6) {
                        Text("Sub-issue of").foregroundStyle(.secondary)
                        StatusIcon(status: parent.status).font(.system(size: 11))
                        Text(model.identifier(of: parent)).foregroundStyle(.secondary).monospacedDigit()
                        Text(parent.title).lineLimit(1)
                    }
                    .font(.system(size: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { Button("Remove from Parent") { model.removeFromParent(task) } }
                .padding(.bottom, 10)
            }
            titleField(font: Self.pageTitleFont)
                .padding(.bottom, 14)
            if pageWidth < Self.twoColumnWidth {
                properties.padding(.bottom, 18)
            }
            MarkdownEditor(
                text: $draft.notes,
                placeholder: String(localized: "Add notes…"),
                minHeight: 60,
                onFocusChange: { isFocused in if !isFocused { saveText() } },
                onPasteImage: { model.attachFile(at: $0, to: task.id, filename: $1)?.storageKey },
                attachmentsFolder: model.attachmentsFolder,
                isRoomy: true,
                documentID: task.id
            )
            HStack(spacing: 8) {
                Button { model.chooseAttachments(for: task) } label: { Image(systemName: "paperclip") }
                    .glassButton(circle: true)
                    .controlSize(.small)
                    .help("Attach File… (⇧⌘A)")
                    .accessibilityLabel("Attach File")
                if draft.notes != task.notes { SaveTextButton(action: saveText) }
            }
            .padding(.top, 10)
            SubIssuesSection(model: model, task: task)
                .padding(.top, 22)
            resources
                .padding(.top, 22)
            Divider()
                .padding(.vertical, 24)
            ActivitySection(model: model, task: task)
        }
    }

    // MARK: Properties

    /// In a column, or in two side by side when they are above the notes.
    private var properties: some View {
        let isBeside = pageWidth >= Self.twoColumnWidth
        let layout = isBeside ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        return layout {
            mainProperties
            VStack(alignment: .leading, spacing: 20) { groupProperties }
        }
    }

    private var mainProperties: some View {
        PageGroup(title: String(localized: "Properties")) {
            PageMenu(title: String(localized: "Status"), selection: laneSelection) {
                ForEach(lanes, id: \.id) { lane in Label(lane.name, systemImage: lane.status.symbol).tag(lane.id) }
            } current: {
                PageValue(icon: { StatusIcon(status: task.status) }, text: lanes.first { $0.id == task.laneId }?.name ?? "")
            }
            PageMenu(title: String(localized: "Priority"), selection: $draft.priority) {
                ForEach(Priority.all, id: \.self) { Text($0.title).tag($0) }
            } current: {
                PageValue(icon: { PriorityIcon(priority: draft.priority) },
                          text: draft.priority == .noPriority ? String(localized: "Set priority") : draft.priority.title,
                          isEmpty: draft.priority == .noPriority)
            }
            PageMenu(title: String(localized: "Type"), selection: $draft.kind) {
                ForEach(TaskKind.all, id: \.self) { kind in Label(kind.title, systemImage: kind.symbol).tag(kind) }
            } current: {
                PageValue(icon: { KindIcon(kind: draft.kind) }, text: draft.kind.title)
            }
            HStack(spacing: 8) {
                let isOverdue = task.status != .done && (draft.dueDate.map(Day.isOverdue) ?? false)
                Image(systemName: "calendar")
                    .foregroundStyle(isOverdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                GlassDatePicker(day: $draft.dueDate)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 30)
            .help("Due date")
            if !task.agent.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: task.agentSession.symbol).foregroundStyle(.secondary).frame(width: 18)
                    agentControl
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 30)
            }
        }
    }

    @ViewBuilder private var groupProperties: some View {
        PageGroup(title: String(localized: "Labels")) { labelEditor.padding(.horizontal, 6) }
        PageGroup(title: String(localized: "Project")) {
            if let project = model.project(of: task) {
                Button {
                    model.destination = .project(project.id)
                    model.projectTab = .workItems
                } label: {
                    PageValue(icon: { ProjectTile(icon: project.icon, size: 16) }, text: project.name)
                }
                .buttonStyle(PageRowStyle())
            }
            let modules = model.modules(forProject: task.projectId)
            if !modules.isEmpty {
                PageMenu(title: String(localized: "Module"), selection: $draft.moduleId) {
                    Text("None").tag(String?.none)
                    ForEach(modules, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                } current: {
                    let name = modules.first { $0.id == draft.moduleId }?.name
                    PageValue(icon: { Image(systemName: "shippingbox").foregroundStyle(.secondary) },
                              text: name ?? String(localized: "Set module"), isEmpty: name == nil)
                }
            }
        }
    }

    // MARK: Resources

    @ViewBuilder private var resources: some View {
        let links = model.links(for: task.id)
        let files = model.attachments(for: task.id)
        let outside = model.outsideLinks(of: task)
        let showsCommit = draft.commitId != nil || isLinkingCommit
        PageSection(title: String(localized: "Resources"), count: links.count + files.count + outside.count + (draft.commitId == nil ? 0 : 1)) {
            Menu {
                Button("Add Link…") { model.taskAddingLink = task }
                Button("Attach File…") { model.chooseAttachments(for: task) }
                Button("Link Commit…") { isLinkingCommit = true }.disabled(showsCommit)
            } label: {
                Image(systemName: "plus")
            }
            .glassMenu(circle: true)
            .controlSize(.small)
            .help("Add a link, a file, or a commit")
            .accessibilityLabel("Add Resource")
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(links, id: \.id) { link in
                    let other = link.kind == .evidence ? nil : (link.sourceItem == task.id ? link.targetItem : link.sourceItem)
                    LinkRow(model: model, task: task, link: link, targetTask: other.flatMap(model.findTask(byID:)))
                }
                if !outside.isEmpty { OutsideLinkChips(links: outside) }
                ForEach(files, id: \.id) { AttachmentRow(model: model, attachment: $0) }
                if showsCommit {
                    GlassGroup {
                        TaskCommitFields(model: model, projectID: task.projectId, commitID: $draft.commitId, commitDate: $draft.commitDate,
                                         completedAt: nil, onSubmit: saveText)
                    }
                }
                if links.isEmpty, files.isEmpty, outside.isEmpty, !showsCommit {
                    Text("Drop files anywhere on this page, or use + to add a link, a file, or a commit.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: Parts

extension View {
    /// For a list of work items: their menu, and a double-click or Return opens the item's page, except
    /// a double-click on its title, which renames it. A tap gesture on the rows would keep a single click
    /// from selecting.
    func opensIssues(in model: AppModel) -> some View {
        contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let task = model.findTask(byID: id) { TaskMenu(model: model, task: task) }
        } primaryAction: { ids in
            guard let id = ids.first, let task = model.findTask(byID: id) else { return }
            // After the title has had the click.
            DispatchQueue.main.async { if model.renamingTaskID != task.id { model.openIssue(task) } }
        }
    }
}

/// A titled group in the properties column.
private struct PageGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PageValue<Icon: View>: View {
    @ViewBuilder let icon: () -> Icon
    let text: String
    var isEmpty = false

    var body: some View {
        HStack(spacing: 8) {
            icon().frame(width: 18)
            Text(text)
                .lineLimit(1)
                .foregroundStyle(isEmpty ? .secondary : .primary)
        }
    }
}

/// A row that lights up under the pointer, with no button around it at rest.
private struct PageRowStyle: ButtonStyle {
    @Environment(\.look) private var look
    @ViewState private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(look.rowHover).opacity(isHovered || configuration.isPressed ? 1 : 0))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

private struct PageMenu<Value: Hashable, Options: View, Current: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options
    @ViewBuilder let current: () -> Current

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options() }
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            current()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(PageRowStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A part of the page under a small title that folds, with a control at its right.
private struct PageSection<Trailing: View, Content: View>: View {
    let title: String
    var count = 0
    var detail: String?
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content
    @ViewState private var isFolded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { isFolded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                            .rotationEffect(.degrees(isFolded ? -90 : 0))
                            .frame(width: 10)
                        Text(title).font(.system(size: 13, weight: .medium))
                        if let detail {
                            Text(detail).font(.system(size: 12).monospacedDigit())
                        } else if count > 0 {
                            Text("\(count)").font(.system(size: 12).monospacedDigit())
                        }
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                trailing()
            }
            if !isFolded { content() }
        }
    }
}

private struct SubIssuesSection: View {
    let model: AppModel
    let task: TaskItem
    @ViewState private var title = ""
    @ViewState private var isAdding = false
    @ViewState private var focusRequest = 0

    var body: some View {
        let children = model.subIssues(of: task)
        Group {
            if children.isEmpty && !isAdding {
                Button(action: begin) {
                    Label("Add sub-issues", systemImage: "plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add Sub-Issue (⌥⌘N)")
            } else {
                PageSection(title: String(localized: "Sub-issues"),
                            detail: children.isEmpty ? nil : "\(children.count { $0.status == .done })/\(children.count)") {
                    Button(action: begin) { Image(systemName: "plus") }
                        .glassButton(circle: true)
                        .controlSize(.small)
                        .help("Add Sub-Issue (⌥⌘N)")
                        .accessibilityLabel("Add Sub-Issue")
                } content: {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(children, id: \.id) { SubIssueRow(model: model, task: $0) }
                        if isAdding { field }
                    }
                }
            }
        }
        .onChange(of: task.id) {
            title = ""
            isAdding = false
        }
        .onChange(of: model.issuePageFocus, initial: true) {
            guard model.issuePageFocus == .subIssue else { return }
            model.issuePageFocus = nil
            begin()
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            StatusIcon(status: .todo).frame(width: 18)
            PlainTextField(
                placeholder: String(localized: "Sub-issue title"), text: $title, focusesOnAppear: true, focusRequest: focusRequest,
                onSubmit: add,
                onCancel: close,
                onEndEditing: { if title.trimmingCharacters(in: .whitespaces).isEmpty { close() } }
            )
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 32)
    }

    private func begin() {
        isAdding = true
        focusRequest += 1
    }

    /// Return adds it and leaves the field ready for the next one.
    private func add() {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, model.addSubIssue(titled: text, to: task) else { return }
        title = ""
        focusRequest += 1
    }

    private func close() {
        title = ""
        isAdding = false
    }
}

private struct SubIssueRow: View {
    let model: AppModel
    let task: TaskItem

    var body: some View {
        HStack(spacing: 0) {
            Button {
                model.setStatus(task.status == .done ? .todo : .done, of: task)
            } label: {
                StatusIcon(status: task.status).frame(width: 18, height: 30).padding(.leading, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(task.status == .done ? "Move back to To Do" : "Mark as Done")
            Button { model.openIssue(task) } label: {
                HStack(spacing: 8) {
                    Text(model.identifier(of: task)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                    Text(task.title).lineLimit(1).foregroundStyle(task.status == .done ? .secondary : .primary)
                    Spacer(minLength: 8)
                    if let due = task.dueDate { DueChip(dueDate: due, isDone: task.status == .done) }
                    if task.priority != .noPriority { PriorityIcon(priority: task.priority) }
                }
            }
            .buttonStyle(PageRowStyle())
        }
        .contextMenu {
            Button("Remove from Parent") { model.removeFromParent(task) }
            Divider()
            TaskMenu(model: model, task: task)
        }
    }
}

// MARK: Activity

/// What happened to a work item, oldest first, like Linear: each change on a line, comments in boxes,
/// and a field for the next comment.
private struct ActivitySection: View {
    let model: AppModel
    let task: TaskItem
    @ViewState private var showsAll = false
    @ViewState private var commentFocus = 0
    @Environment(\.look) private var look
    private static let shortCount = 30

    private enum Entry: Identifiable {
        case change(Int, TaskChange), comment(Comment)

        var id: String {
            switch self {
            case .change(let index, let change): "change-\(index)-\(change.seq)"
            case .comment(let comment): comment.id
            }
        }

        var at: Int64 {
            switch self {
            case .change(_, let change): change.at
            case .comment(let comment): comment.createdAt
            }
        }
    }

    private var entries: [Entry] {
        let changes = model.history(of: task).reversed().enumerated().map { Entry.change($0.offset, $0.element) }
        // Stable for the same moment: a change comes before the comment about it.
        return (changes + model.comments(on: task).map(Entry.comment)).enumerated()
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    var body: some View {
        let entries = entries
        let hidden = showsAll ? 0 : max(0, entries.count - Self.shortCount)
        VStack(alignment: .leading, spacing: 12) {
            Text("Activity").font(.system(size: 15, weight: .semibold))
            if hidden > 0 {
                Button("Show \(hidden) earlier") { showsAll = true }
                    .glassButton()
                    .controlSize(.small)
            }
            ForEach(entries.dropFirst(hidden)) { entry in
                switch entry {
                case .change(_, let change): ActivityLine(model: model, change: change)
                case .comment(let comment): CommentBox(model: model, comment: comment)
                }
            }
            composer
        }
        .onChange(of: task.id) { showsAll = false }
        .onChange(of: model.issuePageFocus, initial: true) {
            guard model.issuePageFocus == .comment else { return }
            model.issuePageFocus = nil
            // Once the field is in the window.
            DispatchQueue.main.async { commentFocus += 1 }
        }
    }

    private var composer: some View {
        let draft = Binding(get: { model.commentDrafts[task.id] ?? "" }, set: { model.commentDrafts[task.id] = $0 })
        return VStack(alignment: .trailing, spacing: 6) {
            MarkdownEditor(
                text: draft, placeholder: String(localized: "Leave a comment…"), minHeight: 44,
                onPasteImage: { model.attachFile(at: $0, to: task.id, filename: $1)?.storageKey },
                attachmentsFolder: model.attachmentsFolder, documentID: task.id, focusRequest: commentFocus,
                onCommandReturn: { model.sendComment(on: task) }
            )
            Button("Comment") { model.sendComment(on: task) }
                .glassButton(prominent: true)
                .controlSize(.small)
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Comment (⌘↩ while typing)")
        }
        .padding(12)
        .background(CommentShape(look: look))
    }
}

/// The box around a comment.
private struct CommentShape: View {
    let look: AppLook

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        shape.fill(look.surface).overlay(shape.strokeBorder(look.hairline, lineWidth: 1))
    }
}

/// "25d ago", with the date and time under the pointer.
private struct Ago: View {
    let at: Int64

    var body: some View {
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        Text(-date.timeIntervalSinceNow < 60 ? String(localized: "just now")
            : date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))
            .foregroundStyle(.secondary)
            .help(TaskDetailView.timestamp(at))
    }
}

private struct ActivityLine: View {
    let model: AppModel
    let change: TaskChange

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: change.symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 18)
            Text("\(Text(change.actor.isEmpty ? String(localized: "You") : change.actor).fontWeight(.medium)) \(change.sentence)")
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(verbatim: "·").foregroundStyle(.tertiary)
            Ago(at: change.at).fixedSize()
        }
        .font(.system(size: 12))
        .contextMenu {
            if change.seq > 0 && change.field != "created" {
                Button("Revert the Change") { model.restore(change) }
            }
        }
    }
}

private struct CommentBox: View {
    let model: AppModel
    let comment: Comment
    /// The text while it's being edited.
    @ViewState private var edited: String?
    @ViewState private var focus = 0
    @ViewState private var isHovered = false
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: comment.author.isEmpty ? "person.crop.circle.fill" : "sparkles")
                    .foregroundStyle(.secondary)
                Text(comment.author.isEmpty ? String(localized: "You") : comment.author).fontWeight(.medium)
                Ago(at: comment.createdAt)
                if let editedAt = comment.editedAt {
                    Text("(edited)").foregroundStyle(.tertiary).help(TaskDetailView.timestamp(editedAt))
                }
                Spacer()
                Menu {
                    Button("Edit") { beginEditing() }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(comment.body, forType: .string)
                    }
                    Divider()
                    Button("Delete Comment", role: .destructive) { model.delete(comment) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .glassMenu(circle: true)
                .controlSize(.mini)
                .opacity(isHovered ? 1 : 0)
                .accessibilityLabel("Comment Actions")
            }
            .font(.system(size: 12))
            MarkdownEditor(
                text: Binding(get: { edited ?? comment.body }, set: { if edited != nil { edited = $0 } }),
                attachmentsFolder: model.attachmentsFolder, isEditable: edited != nil, documentID: comment.id,
                focusRequest: focus, onCommandReturn: edited == nil ? nil : { save() }
            )
            if edited != nil {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { edited = nil }.glassButton()
                    Button("Save") { save() }
                        .glassButton(prominent: true)
                        .disabled(edited?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(CommentShape(look: look))
        .onHover { isHovered = $0 }
    }

    private func beginEditing() {
        edited = comment.body
        focus += 1
    }

    private func save() {
        guard let text = edited?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        model.edit(comment, to: text)
        edited = nil
    }
}

extension TaskChange {
    /// What the change did, to follow who did it: "moved this from To Do to Done".
    var sentence: String {
        func short(_ text: String) -> String {
            let line = text.split(separator: "\n").first.map(String.init) ?? ""
            return field == "commit ID" ? CommitIDPresentation.short(text) : line.count > 80 ? line.prefix(80) + "…" : line
        }
        let (old, new) = (short(oldValue), short(newValue))
        switch field {
        case "created": return String(localized: "created this in \(new)")
        case "status": return String(localized: "moved this from \(old) to \(new)")
        case "notes": return String(localized: "edited the notes")
        case "archived": return String(localized: "archived this")
        case "restored": return String(localized: "restored this")
        case "attachments": return new.isEmpty ? String(localized: "removed \(old)") : String(localized: "attached \(new)")
        case "links": return new.isEmpty ? String(localized: "removed a link: \(old)") : String(localized: "added a link: \(new)")
        default:
            let name = title.lowercased()
            if new.isEmpty { return String(localized: "cleared the \(name) (\(old))") }
            if old.isEmpty { return String(localized: "set the \(name) to \(new)") }
            return String(localized: "changed the \(name) from \(old) to \(new)")
        }
    }
}
