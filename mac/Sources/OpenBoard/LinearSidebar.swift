import OpenBoardCore
import SwiftUI

/// The sidebar's Linear style (Settings > Sidebar): Home, Issues, and Projects on top, pins from every
/// project, then every project in one list. The open project unfolds to its tabs. `SidebarView` draws
/// the header above it; the other style is `PagerPages` and `SpaceBar`.
struct LinearSidebar: View {
    let model: AppModel

    var body: some View {
        if model.projectDraft != nil {
            NewProjectPage(model: model)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        pages
                        pins
                        projects
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .onChange(of: model.destination) {
                    if case .project(let id) = model.destination { proxy.scrollTo(id) }
                }
            }
            footer
        }
    }

    @ViewBuilder
    private var pages: some View {
        SidebarRow(title: "Home", symbol: "house", isSelected: model.destination == .home) { model.go(to: .home) }
        SidebarRow(
            title: "Issues", symbol: "checklist", detail: openCount == 0 ? nil : "\(openCount)",
            isSelected: model.destination == .allIssues
        ) { model.go(to: .allIssues) }
        SidebarRow(
            title: "Projects", symbol: "square.stack.3d.up", isSelected: model.destination == .allProjects
        ) { model.go(to: .allProjects) }
        .appKitPopover(isPresented: projectListShown, arrowEdge: .trailing) {
            ProjectList(model: model)
        }
    }

    @ViewBuilder
    private var pins: some View {
        let pinned = model.projects.map { ($0, model.pinnedItems(forProject: $0.id)) }.filter { !$0.1.isEmpty }
        if !pinned.isEmpty {
            SidebarSection(model: model, id: "pinned", title: "Pinned") {
                ForEach(pinned, id: \.0.id) { project, items in
                    ForEach(items) { PinnedRow(model: model, project: project, item: $0) }
                }
            }
        }
    }

    private var projects: some View {
        SidebarSection(model: model, id: "projects", title: "Your projects") {
            ForEach(Array(model.projects.enumerated()), id: \.element.id) { index, project in
                LinearProjectRow(model: model, project: project, index: index)
                    .id(project.id)
            }
            if model.projects.isEmpty {
                Button("New Project") { model.beginNewProject() }
                    .glassButton()
                    .padding(8)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            BarButton(symbol: "plus", help: "New Project (⇧⌘N)") { model.beginNewProject() }
            Spacer()
            if let first = model.connectorsNeedingAttention.first {
                BarButton(symbol: "puzzlepiece.extension", help: "\(first.name): \(first.attention)") {
                    model.showConnectors()
                }
                .overlay(alignment: .topTrailing) {
                    Circle().fill(.orange).frame(width: 7, height: 7).offset(x: -3, y: 3).allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var openCount: Int {
        model.projects.reduce(0) { $0 + (model.openCounts[$1.id] ?? 0) }
    }

    private var projectListShown: Binding<Bool> {
        Binding(get: { model.isShowingProjectList }, set: { model.isShowingProjectList = $0 })
    }
}

/// A project in the list. A click opens it; the chevron folds its tabs. The open project is unfolded
/// unless its chevron says otherwise. Drag to reorder.
private struct LinearProjectRow: View {
    let model: AppModel
    let project: Project
    let index: Int
    /// What the chevron was last set to; `nil` follows whether the project is open.
    @ViewState private var unfolded: Bool?
    @ViewState private var isHovered = false
    @ViewState private var isTargeted = false

    private var isOpen: Bool { model.destination == .project(project.id) }
    private var showsTabs: Bool { unfolded ?? isOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            row
            if showsTabs {
                ForEach(ProjectTab.allCases) { tab in
                    SidebarRow(title: tab.title, symbol: tab.symbol, isSelected: isOpen && model.projectTab == tab) {
                        model.pager.show(project.id, model: model)
                        if tab == .workItems { model.clearFilters() }
                        model.projectTab = tab
                    }
                    .padding(.leading, 18)
                }
            }
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            ProjectTile(icon: project.icon, size: 18)
            Text(project.name)
                .fontWeight(isOpen ? .medium : .regular)
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(showsTabs ? 90 : 0))
                .frame(width: 16, height: 22)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy(duration: 0.18)) { unfolded = !showsTabs } }
                .opacity(isHovered || showsTabs ? 1 : 0)
                .accessibilityLabel(showsTabs ? "Hide tabs" : "Show tabs")
                .accessibilityAddTraits(.isButton)
            Spacer(minLength: 4)
            if let count = model.openCounts[project.id], count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .help("\(count) open work items")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.06) : .clear)
        }
        .overlay(alignment: .top) {
            if isTargeted { Capsule().fill(.tint).frame(height: 2).offset(y: -1) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.pager.show(project.id, model: model) }
        .onHover { isHovered = $0 }
        .help(index < 9 ? "\(project.name) (⌃\(index + 1))" : project.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { model.pager.show(project.id, model: model) }
        .contextMenu { ProjectMenu(model: model, project: project) }
        .draggable(ProjectDrag(id: project.id)) { ProjectTile(icon: project.icon, size: 22) }
        .dropDestination(for: ProjectDrag.self) { items, _ in
            guard let moved = items.first, moved.id != project.id else { return false }
            model.moveProject(moved.id, to: index)
            return true
        } isTargeted: { isTargeted = $0 }
        .appKitPopover(isPresented: isEditingTheme, arrowEdge: .trailing) {
            ThemeEditor(model: model, project: project)
        }
    }

    private var isEditingTheme: Binding<Bool> {
        Binding(
            get: { model.themeEditorProjectID == project.id },
            set: { if !$0 && model.themeEditorProjectID == project.id { model.themeEditorProjectID = nil } }
        )
    }
}
