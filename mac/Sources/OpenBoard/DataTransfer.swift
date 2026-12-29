import AppKit
import OpenBoardCore
import UniformTypeIdentifiers

enum DataTransfer {
    static func exportFile(from model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OpenBoard Export \(Day.today).json"
        guard panel.runModal() == .OK, let url = panel.url, let json = model.exportJSON() else { return }
        do {
            try json.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    /// One project, in the same file format, so it can be imported into another store.
    static func exportProject(_ project: Project, from model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(project.name) \(Day.today).json"
        guard panel.runModal() == .OK, let url = panel.url, let json = model.exportProjectJSON(project) else { return }
        do {
            try json.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    static func importFile(into model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .commaSeparatedText]
        panel.message = "An OpenBoard export, or a Linear workspace export (CSV)."
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let json: String
        do {
            json = try String(contentsOf: url, encoding: .utf8)
        } catch {
            model.errorMessage = error.localizedDescription
            return
        }
        if url.pathExtension.lowercased() == "csv" {
            importLinear(json, fileName: url.lastPathComponent, into: model)
            return
        }
        guard let mode = askImportMode(fileName: url.lastPathComponent),
              let summary = model.importJSON(json, mode: mode)
        else { return }

        let done = NSAlert()
        done.messageText = "Import Complete"
        done.informativeText = "Imported \(counted(summary.projects, "project")) and \(counted(summary.tasks, "task"))."
        done.runModal()
    }

    /// Shows what a Linear export would bring in, project by project, and imports it when agreed.
    private static func importLinear(_ csv: String, fileName: String, into model: AppModel) {
        guard let plan = model.importLinear(csv, dryRun: true) else { return }
        let alert = NSAlert()
        guard plan.issues > 0 else {
            alert.messageText = "Nothing New to Import"
            alert.informativeText = "All \(counted(plan.skipped, "issue")) in “\(fileName)” were imported before."
            alert.runModal()
            return
        }
        alert.messageText = "Import \(counted(plan.issues, "issue")) from Linear?"
        var lines = plan.projects.map { "\($0.name): \($0.issues)\($0.isNew ? " (new project)" : "")" }
        lines.append("")
        if plan.archived > 0 { lines.append("\(plan.archived) canceled or duplicate, imported as archived.") }
        if plan.skipped > 0 { lines.append("\(plan.skipped) imported before, left as they are.") }
        lines += plan.warnings
        alert.informativeText = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              let summary = model.importLinear(csv, dryRun: false)
        else { return }
        let done = NSAlert()
        done.messageText = "Import Complete"
        done.informativeText = "Imported \(counted(summary.issues, "issue")) into \(counted(UInt32(summary.projects.count), "project"))."
        done.runModal()
    }

    private static func askImportMode(fileName: String) -> ImportMode? {
        let alert = NSAlert()
        alert.messageText = "Import “\(fileName)”?"
        alert.informativeText = """
            Merge adds the file’s projects and tasks and updates the ones you already have. \
            Replace All deletes your current data first.
            """
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Replace All")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[1].hasDestructiveAction = true
        return switch alert.runModal() {
        case .alertFirstButtonReturn: .merge
        case .alertSecondButtonReturn: .replace
        default: nil
        }
    }
}
