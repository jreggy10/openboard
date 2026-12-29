import AppKit
import SwiftUI

enum SettingKey {
    static let appearance = "appearance"
    static let accent = "accent"
    static let appIcon = "appIcon"
    static let appIconLook = "appIconLook"
    static let density = "cardDensity"
    static let look = "look"
    static let sidebarStyle = "sidebarStyle"
    static let issuesScope = "issuesScope"
    static let issuesGrouping = "issuesGrouping"
    static let projectsSort = "projectsSort"
    static let projectsSortReversed = "projectsSortReversed"
    static let showTaskID = "showTaskID"
    static let showPriority = "showPriority"
    static let showDueDate = "showDueDate"
    static let commitDestination = "commitDestination"
    static let showCommitDate = "showCommitDate"
    static let showLabels = "showLabels"
    static let showModule = "showModule"
    static let showBacklogColumn = "showBacklogColumn"
    static let workLayout = "workLayout"
    static let doneWindow = "doneWindow"
    static let swimlanes = "swimlanes"
    static let launchPage = "launchPage"
    static let lastProjectID = "lastProjectID"
    static let newTaskPosition = "newTaskPosition"
    static let confirmDeletes = "confirmDeletes"
    static let automaticBackups = "automaticBackups"
    static let lastBackupAt = "lastBackupAt"
    static let settingsTab = "settingsTab"
    static let swipeBetweenProjects = "swipeBetweenProjects"
    static let themeTint = "themeTint"
    static let sidebarShowsPlanning = "sidebarShowsPlanning"
    static let sidebarWidth = "sidebarWidth"
    static let foldedSidebarSections = "foldedSidebarSections"
    static let sidebarAutoHides = "sidebarAutoHides"
    static let cardStyle = "cardStyle"
    static let interfaceStyle = "interfaceStyle"
    static let pageFrame = "pageFrame"
    static let pageFrameWidth = "pageFrameWidth"
    static let pageCornerRadius = "pageCornerRadius"
    static let pageFrameInFullScreen = "pageFrameInFullScreen"

    static func registerDefaults(in defaults: UserDefaults) {
        defaults.register(defaults: [
            look: AppLook.linear.rawValue,
            sidebarStyle: SidebarStyle.linear.rawValue,
            issuesScope: IssueScope.active.rawValue,
            issuesGrouping: IssueGrouping.status.rawValue,
            projectsSort: ProjectSort.manual.rawValue,
            projectsSortReversed: false,
            appearance: AppAppearance.system.rawValue,
            accent: AccentChoice.indigo.rawValue,
            appIcon: AppIconStyle.standard.rawValue,
            appIconLook: AppIconLook.light.rawValue,
            density: CardDensity.compact.rawValue,
            showTaskID: true,
            showPriority: true,
            showDueDate: true,
            showCommitDate: true,
            commitDestination: CommitDestination.openboard.rawValue,
            showLabels: true,
            showModule: true,
            showBacklogColumn: true,
            workLayout: WorkLayout.kanban.rawValue,
            doneWindow: DoneWindow.month.rawValue,
            swimlanes: SwimlaneGroup.none.rawValue,
            launchPage: LaunchPage.lastProject.rawValue,
            newTaskPosition: NewTaskPosition.bottom.rawValue,
            confirmDeletes: true,
            automaticBackups: true,
            swipeBetweenProjects: true,
            themeTint: ThemeTint.off.rawValue,
            sidebarShowsPlanning: true,
            sidebarWidth: Sidebar.defaultWidth,
            foldedSidebarSections: "",
            sidebarAutoHides: true,
            cardStyle: SurfaceStyle.solid.rawValue,
            interfaceStyle: SurfaceStyle.solid.rawValue,
            pageFrame: true,
            pageFrameWidth: PageFrame.defaultWidth,
            pageCornerRadius: PageFrame.defaultCornerRadius,
            pageFrameInFullScreen: FullScreenFrame.keep.rawValue,
        ])
    }
}

extension UserDefaults {
    func choice<Value: RawRepresentable>(_ key: String, default fallback: Value) -> Value where Value.RawValue == String {
        guard let raw = string(forKey: key) else { return fallback }
        return Value(rawValue: raw) ?? fallback
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case system, indigo, blue, purple, pink, red, orange, green, teal, graphite

    var id: Self { self }

    var title: String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    /// `nil` follows the accent color chosen in System Settings.
    var color: Color? {
        switch self {
        case .system: nil
        case .indigo: .indigo
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        case .graphite: .gray
        }
    }
}

/// The whole app's look. Picking one also sets the settings it is made of (`apply`), and each of those
/// can still be changed on its own.
enum AppLook: String, CaseIterable, Identifiable {
    case linear, classic

    var id: Self { self }

    var title: String {
        switch self {
        case .linear: "Linear"
        case .classic: "Classic"
        }
    }

    func apply(to defaults: UserDefaults) {
        let isLinear = self == .linear
        let surface: SurfaceStyle = isLinear ? .solid : .glass
        defaults.set(rawValue, forKey: SettingKey.look)
        defaults.set(surface.rawValue, forKey: SettingKey.interfaceStyle)
        defaults.set(surface.rawValue, forKey: SettingKey.cardStyle)
        defaults.set((isLinear ? ThemeTint.off : .window).rawValue, forKey: SettingKey.themeTint)
        defaults.set((isLinear ? AccentChoice.indigo : .blue).rawValue, forKey: SettingKey.accent)
        defaults.set((isLinear ? CardDensity.compact : .comfortable).rawValue, forKey: SettingKey.density)
    }
}

/// Every project in one list, or one project at a time like Arc's Spaces.
enum SidebarStyle: String, CaseIterable, Identifiable {
    case linear, classic

    var id: Self { self }

    var title: String {
        switch self {
        case .linear: "All projects"
        case .classic: "One at a time"
        }
    }
}

enum CardDensity: String, CaseIterable, Identifiable {
    case comfortable, compact

    var id: Self { self }

    var title: String {
        switch self {
        case .comfortable: "Comfortable"
        case .compact: "Compact"
        }
    }

    var padding: CGFloat {
        self == .compact ? 8 : 12
    }

    var spacing: CGFloat {
        self == .compact ? 6 : 8
    }
}

enum DoneWindow: String, CaseIterable, Identifiable {
    case week, month, all

    var id: Self { self }

    var title: String {
        switch self {
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        case .all: "All tasks"
        }
    }

    /// Done tasks completed before this moment are hidden from Done lanes.
    var cutoffMillis: Int64? {
        let days: Double? = switch self {
        case .week: 7
        case .month: 30
        case .all: nil
        }
        return days.map { Int64((Date.now.timeIntervalSince1970 - $0 * 86_400) * 1000) }
    }
}

enum LaunchPage: String, CaseIterable, Identifiable {
    case home, lastProject

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .lastProject: "Last viewed project"
        }
    }
}

enum WorkLayout: String, CaseIterable, Identifiable {
    case kanban, list

    var id: Self { self }

    var title: String {
        switch self {
        case .kanban: "Kanban"
        case .list: "List"
        }
    }

    var symbol: String {
        switch self {
        case .kanban: "rectangle.split.3x1"
        case .list: "list.bullet"
        }
    }
}

enum SwimlaneGroup: String, CaseIterable, Identifiable {
    case none, module, priority, label

    var id: Self { self }

    var title: String {
        switch self {
        case .none: "None"
        case .module: "Module"
        case .priority: "Priority"
        case .label: "Label"
        }
    }
}

/// Solid, or Liquid Glass: board cards (Settings > Board), and the buttons, menus, and panels around
/// them (Settings > Appearance).
enum SurfaceStyle: String, CaseIterable, Identifiable {
    case solid, glass

    var id: Self { self }

    var title: String {
        switch self {
        case .solid: "Solid"
        case .glass: "Liquid Glass"
        }
    }
}


/// The themed frame around the content area, like Arc's page frame: the content sits on a rounded
/// card and the project's theme shows around it, continuing the sidebar's colors.
enum PageFrame {
    static let defaultWidth = 8.0
    static let defaultCornerRadius = 10.0
    static let widths = 2.0...16.0
    static let cornerRadii = 0.0...20.0
}

enum FullScreenFrame: String, CaseIterable, Identifiable {
    case keep, hide

    var id: Self { self }

    var title: String {
        switch self {
        case .keep: "Keep frame"
        case .hide: "Hide frame"
        }
    }
}

enum NewTaskPosition: String, CaseIterable, Identifiable {
    case top, bottom

    var id: Self { self }

    var title: String {
        switch self {
        case .top: "Top of the lane"
        case .bottom: "Bottom of the lane"
        }
    }
}

/// Applies the chosen accent and light or dark mode to a window's content.
struct Themed: ViewModifier {
    @AppStorage(SettingKey.accent) private var accent: AccentChoice = .blue
    @AppStorage(SettingKey.appearance) private var appearance: AppAppearance = .system
    @AppStorage(SettingKey.look) private var look: AppLook = .linear

    func body(content: Content) -> some View {
        content
            .environment(\.look, look)
            .tint(accent.color)
            .onChange(of: appearance, initial: true) { NSApp.appearance = appearance.nsAppearance }
    }
}

enum CommitDestination: String, CaseIterable, Identifiable {
    case openboard, github, gitnav
    var id: Self { self }
    var title: String {
        switch self {
        case .openboard: "OpenBoard"
        case .github: "GitHub"
        case .gitnav: "GitNav"
        }
    }
}
