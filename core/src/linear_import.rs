//! Imports a whole Linear workspace from its CSV export: every issue lands in its own project, with
//! its type, labels, dates, and links. It builds the same file an OpenBoard export holds and loads it
//! through `transfer`, so an import is all or nothing. A task's id comes from the issue's Linear id,
//! which is how a second import knows what it already brought in and leaves it alone.

use std::collections::{HashMap, HashSet};

use rusqlite::Connection;
use serde::Serialize;

use crate::db;
use crate::error::CoreError;
use crate::external_import::{map_priority, map_status, parse_csv};
use crate::model::{
    AgentSession, DEFAULT_PROJECT_ICON, DEFAULT_THEME_INTENSITY, ItemLink, Lane, LinkKind, PROJECT_COLORS, Priority,
    Project, TaskChange, TaskItem, TaskKind, TaskLabel, TaskStatus, ThemeMode, suggested_key,
};
use crate::transfer::{self, ExportFile, ImportMode};

/// Where issues without a Linear project go.
const NO_PROJECT: &str = "No Project";
const LABEL_COLORS: [&str; 8] = ["blue", "purple", "green", "orange", "teal", "pink", "yellow", "indigo"];

/// What an import did, or with a dry run, what it would do.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct LinearImportSummary {
    pub dry_run: bool,
    pub issues: u32,
    /// Issues an earlier import brought in, left as they are now.
    pub skipped: u32,
    /// Canceled and duplicate issues, which arrive archived. Counted in `issues` too.
    pub archived: u32,
    pub links: u32,
    /// By name.
    pub projects: Vec<LinearImportProject>,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct LinearImportProject {
    pub name: String,
    pub is_new: bool,
    pub issues: u32,
}

/// One row of the export, read.
struct Issue {
    identifier: String,
    project: String,
    title: String,
    description: String,
    status_name: String,
    status: TaskStatus,
    is_canceled: bool,
    priority: Priority,
    kind: TaskKind,
    labels: Vec<String>,
    due_date: Option<String>,
    created_at: i64,
    finished_at: Option<i64>,
    parents: Vec<String>,
    blocked_by: Vec<String>,
    related: Vec<String>,
}

/// Where one Linear project's issues go: a project in the store, or a new one.
struct Target {
    project: Project,
    is_new: bool,
    lanes: Vec<Lane>,
    lanes_changed: bool,
    /// Label ids by lowercase name.
    labels: HashMap<String, String>,
    issues: u32,
}

pub(crate) fn import(
    connection: &mut Connection,
    content: &str,
    dry_run: bool,
) -> Result<LinearImportSummary, CoreError> {
    let now = db::now_millis();
    let mut warnings = Vec::new();
    let mut issues = read_issues(content, now, &mut warnings)?;
    // Numbers are handed out in this order, so they follow the order the issues were made in.
    issues.sort_by_key(|issue| issue.created_at);

    let mut saved: HashMap<String, TaskItem> = HashMap::new();
    for issue in &issues {
        if let Ok(task) = db::task(connection, &task_id(&issue.identifier)) {
            saved.insert(issue.identifier.clone(), task);
        }
    }

    // A project an earlier import filled keeps getting its issues, even renamed since.
    let mut known: HashMap<String, String> = HashMap::new();
    for issue in &issues {
        if let Some(task) = saved.get(&issue.identifier) {
            known.entry(issue.project.to_lowercase()).or_insert_with(|| task.project_id.clone());
        }
    }
    let in_store = db::projects(connection, true)?;

    let mut targets: HashMap<String, Target> = HashMap::new();
    let mut labels = Vec::new();
    let mut tasks: Vec<TaskItem> = Vec::new();
    let mut history = Vec::new();
    let mut archived = 0;
    for issue in issues.iter().filter(|issue| !saved.contains_key(&issue.identifier)) {
        let name_key = issue.project.to_lowercase();
        if !targets.contains_key(&name_key) {
            let existing = known.get(&name_key).and_then(|id| in_store.iter().find(|project| &project.id == id));
            // Active projects come before archived ones.
            let existing = existing.or_else(|| {
                let mut named: Vec<&Project> =
                    in_store.iter().filter(|project| project.name.trim().to_lowercase() == name_key).collect();
                named.sort_by_key(|project| project.archived);
                named.first().copied()
            });
            let added = targets.values().filter(|target| target.is_new).count();
            let target = match existing {
                Some(project) => existing_target(connection, project)?,
                None => new_target(connection, &issue.project, in_store.len() + added, added as i64, now)?,
            };
            targets.insert(name_key.clone(), target);
        }
        let target = targets.get_mut(&name_key).expect("made above");
        target.issues += 1;

        let lane = target.lane_for(issue);
        let mut label_ids = Vec::new();
        for name in &issue.labels {
            let id = target.labels.entry(name.to_lowercase()).or_insert_with(|| {
                let id = db::new_id();
                labels.push(TaskLabel {
                    id: id.clone(),
                    project_id: target.project.id.clone(),
                    name: name.clone(),
                    color: label_color(name).into(),
                    sort_order: 1_000 + labels.len() as i64,
                });
                id
            });
            if !label_ids.contains(id) {
                label_ids.push(id.clone());
            }
        }
        let id = task_id(&issue.identifier);
        history.push(TaskChange {
            task_id: id.clone(),
            at: issue.created_at,
            field: "created".into(),
            old_value: String::new(),
            new_value: lane.name.clone(),
            actor: "linear".into(),
            outcome: String::new(),
            seq: 0,
        });
        let finished = (lane.status == TaskStatus::Done).then(|| issue.finished_at.unwrap_or(issue.created_at));
        if issue.is_canceled {
            archived += 1;
        }
        let origin = format!("Linear: {}", issue.identifier);
        tasks.push(TaskItem {
            id,
            project_id: target.project.id.clone(),
            lane_id: lane.id,
            number: 0,
            title: issue.title.clone(),
            notes: if issue.description.is_empty() { origin } else { format!("{origin}\n\n{}", issue.description) },
            status: lane.status,
            priority: issue.priority,
            due_date: issue.due_date.clone(),
            sort_order: 0,
            created_at: issue.created_at,
            completed_at: finished,
            commit_id: None,
            commit_date: None,
            label_ids,
            kind: issue.kind,
            cycle_id: None,
            module_id: None,
            archived_at: issue.is_canceled.then(|| issue.finished_at.unwrap_or(now)),
            agent: String::new(),
            agent_session: AgentSession::None,
            agent_claim: String::new(),
            parent_id: None,
        });
    }
    order_lanes(connection, &mut tasks)?;

    let added: HashSet<&str> = tasks.iter().map(|task| task.id.as_str()).collect();
    let links = item_links(&issues, &saved, &added, now);
    let mut projects: Vec<LinearImportProject> = targets
        .values()
        .map(|target| LinearImportProject {
            name: target.project.name.clone(),
            is_new: target.is_new,
            issues: target.issues,
        })
        .collect();
    projects.sort_by_key(|project| project.name.to_lowercase());
    let summary = LinearImportSummary {
        dry_run,
        issues: tasks.len() as u32,
        skipped: saved.len() as u32,
        archived,
        links: links.len() as u32,
        projects,
        warnings,
    };
    if dry_run || tasks.is_empty() {
        return Ok(summary);
    }

    let mut targets: Vec<Target> = targets.into_values().collect();
    targets.sort_by_key(|target| target.project.sort_order);
    let file = ExportFile {
        format: transfer::FORMAT.into(),
        version: transfer::VERSION,
        exported_at: now,
        lanes: targets.iter().filter(|t| t.is_new || t.lanes_changed).flat_map(|t| t.lanes.clone()).collect(),
        projects: targets.into_iter().filter(|target| target.is_new).map(|target| target.project).collect(),
        labels,
        cycles: Vec::new(),
        modules: Vec::new(),
        tasks,
        pins: Vec::new(),
        history,
        links,
        outside_links: Vec::new(),
        attachments: Vec::new(),
        comments: Vec::new(),
        time_entries: Vec::new(),
    };
    transfer::load(connection, &file, ImportMode::Merge)?;
    Ok(summary)
}

fn task_id(identifier: &str) -> String {
    format!("linear-{}", identifier.trim().to_lowercase())
}

/// The same name gets the same color in every project.
fn label_color(name: &str) -> &'static str {
    let sum = name.to_lowercase().bytes().fold(0usize, |sum, byte| sum.wrapping_mul(31).wrapping_add(byte as usize));
    LABEL_COLORS[sum % LABEL_COLORS.len()]
}

fn existing_target(connection: &Connection, project: &Project) -> Result<Target, CoreError> {
    let labels =
        db::labels(connection, &project.id)?.into_iter().map(|label| (label.name.to_lowercase(), label.id)).collect();
    Ok(Target {
        project: project.clone(),
        is_new: false,
        lanes: db::lanes(connection, &project.id)?,
        lanes_changed: false,
        labels,
        issues: 0,
    })
}

fn new_target(connection: &Connection, name: &str, count: usize, added: i64, now: i64) -> Result<Target, CoreError> {
    let project = Project {
        id: db::new_id(),
        name: name.into(),
        notes: String::new(),
        archived: false,
        sort_order: db::next_project_order(connection)? + added,
        created_at: now,
        // Loading the file makes it unique.
        key: suggested_key(name),
        icon: DEFAULT_PROJECT_ICON.into(),
        color: PROJECT_COLORS[count % PROJECT_COLORS.len()].into(),
        theme_colors: Vec::new(),
        theme_mode: ThemeMode::Auto,
        theme_intensity: DEFAULT_THEME_INTENSITY,
        theme_grain: 0,
    };
    let lanes = db::DEFAULT_LANES
        .into_iter()
        .enumerate()
        .map(|(order, (name, status))| Lane {
            id: db::new_id(),
            project_id: project.id.clone(),
            name: name.into(),
            status,
            sort_order: order as i64,
        })
        .collect();
    Ok(Target { project, is_new: true, lanes, lanes_changed: true, labels: HashMap::new(), issues: 0 })
}

impl Target {
    /// The lane named like the issue's status, else the first of its type. "In Review" gets a lane of
    /// its own, before Done.
    fn lane_for(&mut self, issue: &Issue) -> Lane {
        let plain = |name: &str| name.to_lowercase().replace([' ', '-', '_'], "");
        let wanted = plain(&issue.status_name);
        if let Some(lane) = self.lanes.iter().find(|lane| lane.status == issue.status && plain(&lane.name) == wanted) {
            return lane.clone();
        }
        if wanted == "inreview" {
            let lane = Lane {
                id: db::new_id(),
                project_id: self.project.id.clone(),
                name: "In Review".into(),
                status: TaskStatus::Doing,
                sort_order: 0,
            };
            let at = self.lanes.iter().position(|lane| lane.status == TaskStatus::Done).unwrap_or(self.lanes.len());
            self.lanes.insert(at, lane);
            for (order, lane) in self.lanes.iter_mut().enumerate() {
                lane.sort_order = order as i64;
            }
            self.lanes_changed = true;
            return self.lanes[at].clone();
        }
        self.lanes.iter().find(|lane| lane.status == issue.status).unwrap_or(&self.lanes[0]).clone()
    }
}

/// Puts the new tasks of each lane below the ones it has: urgent first, then oldest first. Finished
/// ones go newest first.
fn order_lanes(connection: &Connection, tasks: &mut [TaskItem]) -> Result<(), CoreError> {
    let mut by_lane: HashMap<String, Vec<usize>> = HashMap::new();
    for (index, task) in tasks.iter().enumerate() {
        by_lane.entry(task.lane_id.clone()).or_default().push(index);
    }
    for (lane_id, mut indexes) in by_lane {
        let start = db::task_ids_in_lane(connection, &lane_id)?
            .last()
            .map(|id| db::task(connection, id))
            .transpose()?
            .map_or(0, |task| task.sort_order + 1);
        indexes.sort_by_key(|&index| {
            let task = &tasks[index];
            match task.completed_at {
                Some(at) => (0, -at),
                None => (priority_rank(task.priority), task.created_at),
            }
        });
        for (offset, index) in indexes.into_iter().enumerate() {
            tasks[index].sort_order = start + offset as i64;
        }
    }
    Ok(())
}

fn priority_rank(priority: Priority) -> i64 {
    match priority {
        Priority::Urgent => 0,
        Priority::High => 1,
        Priority::Medium => 2,
        Priority::Low => 3,
        Priority::NoPriority => 4,
    }
}

/// Links that touch a new task and have both ends here. "Blocked by" becomes `blocks`; a parent or a
/// related issue becomes `relates`.
fn item_links(issues: &[Issue], saved: &HashMap<String, TaskItem>, added: &HashSet<&str>, now: i64) -> Vec<ItemLink> {
    let present: HashSet<String> =
        saved.keys().map(|identifier| task_id(identifier)).chain(added.iter().map(|id| id.to_string())).collect();
    let mut seen = HashSet::new();
    let mut links = Vec::new();
    for issue in issues {
        let id = task_id(&issue.identifier);
        let blockers = issue.blocked_by.iter().map(|other| (LinkKind::Blocks, other));
        let relatives = issue.parents.iter().chain(&issue.related).map(|other| (LinkKind::Relates, other));
        for (kind, other) in blockers.chain(relatives) {
            let other = task_id(other);
            if other == id || !present.contains(&other) || !(added.contains(id.as_str()) || added.contains(&*other)) {
                continue;
            }
            // Related issues name each other; one link covers both.
            let pair = if kind == LinkKind::Relates && id < other { (&id, &other) } else { (&other, &id) };
            let link_id = format!("{}-{}-{}", pair.0, kind.as_str(), pair.1);
            if seen.insert(link_id.clone()) {
                links.push(ItemLink {
                    id: link_id,
                    source_item: pair.0.clone(),
                    kind,
                    target_item: Some(pair.1.clone()),
                    target_ref: None,
                    created_at: now,
                });
            }
        }
    }
    links
}

fn read_issues(content: &str, now: i64, warnings: &mut Vec<String>) -> Result<Vec<Issue>, CoreError> {
    let rows = parse_csv(content.trim_start_matches('\u{feff}').trim());
    let Some((header, data)) = rows.split_first() else {
        return Err(CoreError::import("The file is empty."));
    };
    let columns: HashMap<String, usize> =
        header.iter().enumerate().map(|(index, name)| (name.trim().to_lowercase(), index)).collect();
    for needed in ["id", "title", "status"] {
        if !columns.contains_key(needed) {
            return Err(CoreError::import(format!(
                "This doesn't look like a Linear workspace export: it has no '{needed}' column."
            )));
        }
    }
    if !columns.contains_key("project") {
        warnings.push(format!("The file has no 'Project' column, so every issue goes to \"{NO_PROJECT}\"."));
    }

    let mut issues = Vec::new();
    let mut seen = HashSet::new();
    let mut untitled = 0;
    let mut undated = Vec::new();
    for row in data {
        let cell = |name: &str| columns.get(name).and_then(|&index| row.get(index)).map_or("", |cell| cell.trim());
        let list = |name: &str| -> Vec<String> {
            cell(name).split([',', ';']).map(str::trim).filter(|part| !part.is_empty()).map(str::to_string).collect()
        };
        let identifier = cell("id").to_string();
        if identifier.is_empty() || cell("title").is_empty() {
            // A blank last line is not worth a word.
            if row.iter().any(|cell| !cell.trim().is_empty()) {
                untitled += 1;
            }
            continue;
        }
        if !seen.insert(identifier.to_lowercase()) {
            return Err(CoreError::import(format!("Issue {identifier} is in the file twice.")));
        }
        let mut date = |name: &str| {
            let text = cell(name);
            let read = parse_date(text);
            if read.is_none() && !text.is_empty() {
                undated.push(format!("{identifier} ({name}: {text})"));
            }
            read
        };
        let status_name = cell("status").to_string();
        let canceled = date("canceled");
        let is_canceled = matches!(status_name.to_lowercase().as_str(), "canceled" | "cancelled" | "duplicate");
        let (kind, labels) = split_kind(list("labels"));
        issues.push(Issue {
            project: Some(cell("project")).filter(|name| !name.is_empty()).unwrap_or(NO_PROJECT).to_string(),
            title: cell("title").to_string(),
            description: cell("description").to_string(),
            status: if is_canceled { TaskStatus::Done } else { map_status(&status_name) },
            status_name,
            is_canceled,
            priority: map_priority(cell("priority")),
            kind,
            labels,
            // A due date is a calendar day: take the text's own day, whatever the time zone.
            due_date: date("due date").map(|date| date.day),
            created_at: date("created").map_or(now, |date| date.millis),
            finished_at: date("completed").or(canceled).map(|date| date.millis),
            parents: list("parent issue"),
            blocked_by: list("blocked by"),
            related: list("related to"),
            identifier,
        });
    }
    if untitled > 0 {
        warnings.push(format!("{untitled} rows without an ID or title were left out."));
    }
    if !undated.is_empty() {
        let shown = undated.iter().take(5).cloned().collect::<Vec<_>>().join(", ");
        warnings.push(format!("{} dates couldn't be read: {shown}", undated.len()));
    }
    if issues.is_empty() {
        return Err(CoreError::import("The file has no issues."));
    }
    Ok(issues)
}

/// The issue type its labels name, and the other labels.
fn split_kind(labels: Vec<String>) -> (TaskKind, Vec<String>) {
    let mut kind = TaskKind::Task;
    let mut rest = Vec::new();
    for label in labels {
        let named = match label.to_lowercase().as_str() {
            "bug" => Some(TaskKind::Bug),
            "feature" => Some(TaskKind::Feature),
            "improvement" => Some(TaskKind::Improvement),
            _ => None,
        };
        match named {
            Some(named) if kind == TaskKind::Task => kind = named,
            _ => rest.push(label),
        }
    }
    (kind, rest)
}

struct Date {
    /// `YYYY-MM-DD` as written.
    day: String,
    millis: i64,
}

/// Reads `2026-11-13T21:55:34.345Z`, `2026-11-13`, and `Fri Nov 13 2026 21:55:34 GMT+0000 (GMT)`.
fn parse_date(text: &str) -> Option<Date> {
    let text = text.trim();
    let (year, month, day, time) = if text.as_bytes().first()?.is_ascii_digit() {
        let mut parts = text.get(..10)?.split('-');
        let (year, month, day) = (parts.next()?, parts.next()?, parts.next()?);
        (year.parse().ok()?, month.parse().ok()?, day.parse().ok()?, text.get(11..).unwrap_or(""))
    } else {
        let rest = text.split_once(' ')?.1;
        let mut parts = rest.splitn(4, ' ');
        let (month, day, year) = (parts.next()?, parts.next()?, parts.next()?);
        const MONTHS: &str = "JanFebMarAprMayJunJulAugSepOctNovDec";
        let month = MONTHS.find(month).filter(|at| month.len() == 3 && at % 3 == 0)? as i64 / 3 + 1;
        (year.parse().ok()?, month, day.parse().ok()?, parts.next().unwrap_or(""))
    };
    let day_text = format!("{year:04}-{month:02}-{day:02}");
    crate::model::validate_date(&day_text).ok()?;
    let millis = (days_from_civil(year, month, day) * 86_400 + seconds_of(time)?) * 1_000;
    Some(Date { day: day_text, millis })
}

/// Seconds into the day in UTC, from `21:55:34.345Z`, `21:55:34+02:00`, or `21:55:34 GMT+0200 (…)`.
fn seconds_of(time: &str) -> Option<i64> {
    let time = time.split('(').next().unwrap_or("").trim();
    if time.is_empty() {
        return Some(0);
    }
    let end = time.find(|c: char| !c.is_ascii_digit() && c != ':' && c != '.').unwrap_or(time.len());
    let mut seconds = 0;
    let mut unit = 3_600;
    for part in time[..end].split('.').next()?.split(':') {
        seconds += part.parse::<i64>().ok()? * unit;
        unit /= 60;
    }
    let zone: String = time[end..].trim().trim_start_matches("GMT").trim_start_matches("UTC").replace(':', "");
    let sign = match zone.chars().next() {
        Some('+') => 1,
        Some('-') => -1,
        _ => return Some(seconds),
    };
    let (hours, minutes) = (zone.get(1..3)?.parse::<i64>().ok()?, zone.get(3..5).unwrap_or("0").parse::<i64>().ok()?);
    Some(seconds - sign * (hours * 3_600 + minutes * 60))
}

/// Days from 1970-01-01 to a Gregorian date.
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year.rem_euclid(400);
    let of_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::{IN_MEMORY, ProjectStore};
    use std::sync::Arc;

    const HEADER: &str = "ID,Team,Title,Description,Status,Priority,Project,Labels,Created,Completed,Canceled,\
                          Due Date,Parent issue,Related to,Blocked by\n";

    fn workspace() -> String {
        format!(
            "{HEADER}\
             JRD-3,Dev,Accept a deposit,\"Line 1\nLine 2\",Done,High,malipo-pro,\"Feature, Billing\",2026-11-03T10:00:00.000Z,2026-11-05T12:30:00.000Z,,,,,\n\
             JRD-1,Dev,Overdue shows wrong,,Todo,High,malipo-pro,Bug,2026-11-01T10:00:00.000Z,,,2026-12-05,,,JRD-3\n\
             JRD-2,Dev,Share the palette,,In Review,No priority,Norita,,Mon Nov 02 2026 10:00:00 GMT+0000 (GMT),,,,,JRD-1,\n\
             JRD-4,Dev,Dropped idea,,Canceled,Low,Norita,,2026-11-04T10:00:00.000Z,,2026-11-06T10:00:00.000Z,,,,\n\
             JRD-5,Dev,Loose end,,Backlog,Urgent,,,2026-11-05T10:00:00.000Z,,,,JRD-2,,\n"
        )
    }

    fn store() -> Arc<ProjectStore> {
        ProjectStore::open(IN_MEMORY.into()).unwrap()
    }

    fn project(store: &ProjectStore, name: &str) -> Project {
        store.projects(true).unwrap().into_iter().find(|project| project.name == name).unwrap()
    }

    fn task(store: &ProjectStore, identifier: &str) -> TaskItem {
        store.task(task_id(identifier)).unwrap().unwrap()
    }

    #[test]
    fn issues_land_in_their_own_projects() {
        let store = store();
        let summary = store.import_linear(workspace(), false).unwrap();
        assert_eq!((summary.issues, summary.skipped, summary.archived, summary.links), (5, 0, 1, 3));
        assert_eq!(summary.warnings, Vec::<String>::new());
        let names: Vec<_> = summary.projects.iter().map(|p| (p.name.as_str(), p.is_new, p.issues)).collect();
        assert_eq!(names, [("malipo-pro", true, 2), ("No Project", true, 1), ("Norita", true, 2)]);
        // Numbers follow the order the issues were made in.
        let numbers: Vec<_> = ["JRD-1", "JRD-3"].iter().map(|id| task(&store, id).number).collect();
        assert_eq!(numbers, [1, 2]);
        assert_eq!(store.tasks(project(&store, "Norita").id).unwrap().len(), 1, "the canceled one is archived");
    }

    #[test]
    fn types_labels_dates_and_notes_come_along() {
        let store = store();
        store.import_linear(workspace(), false).unwrap();
        let done = task(&store, "JRD-3");
        assert_eq!(done.kind, TaskKind::Feature);
        assert_eq!(done.notes, "Linear: JRD-3\n\nLine 1\nLine 2");
        assert_eq!(done.created_at, 1_793_700_000_000);
        assert_eq!(done.completed_at, Some(1_793_881_800_000));
        let labels = store.labels(done.project_id.clone()).unwrap();
        assert_eq!(labels.iter().map(|l| l.name.as_str()).collect::<Vec<_>>(), ["Billing"]);
        assert_eq!(done.label_ids, [labels[0].id.clone()]);
        let bug = task(&store, "JRD-1");
        assert_eq!(
            (bug.kind, bug.status, bug.due_date.as_deref()),
            (TaskKind::Bug, TaskStatus::Todo, Some("2026-12-05"))
        );
        assert_eq!(store.search("JRD-3".into(), 5).unwrap().tasks[0].id, done.id);
        assert_eq!(store.task_history(done.id).unwrap()[0].at, done.created_at);
    }

    #[test]
    fn in_review_gets_a_lane_before_done_where_it_is_used() {
        let store = store();
        store.import_linear(workspace(), false).unwrap();
        let names = |project: &str| -> Vec<String> {
            store.lanes(super::tests::project(&store, project).id).unwrap().into_iter().map(|lane| lane.name).collect()
        };
        assert_eq!(names("Norita"), ["Backlog", "To Do", "In Progress", "In Review", "Done"]);
        assert_eq!(names("malipo-pro"), ["Backlog", "To Do", "In Progress", "Done"]);
        assert_eq!(task(&store, "JRD-2").status, TaskStatus::Doing);
        assert!(task(&store, "JRD-4").archived_at.is_some());
    }

    #[test]
    fn an_existing_project_takes_the_issues_and_keeps_its_own() {
        let store = store();
        let mine = store.create_project("norita".into()).unwrap();
        let lanes = store.lanes(mine.id.clone()).unwrap();
        let own = store.create_task(lanes[3].id.clone(), "Already here".into(), true).unwrap();
        let summary = store.import_linear(workspace(), false).unwrap();
        assert!(!summary.projects.iter().find(|p| p.name == "norita").unwrap().is_new);
        assert_eq!(store.projects(true).unwrap().len(), 3);
        assert_eq!(task(&store, "JRD-2").number, own.number + 1);
        let lanes: Vec<_> = store.lanes(mine.id).unwrap().into_iter().map(|lane| lane.name).collect();
        assert_eq!(lanes, ["Backlog", "To Do", "In Progress", "In Review", "Done"]);
        assert_eq!(store.task(own.id.clone()).unwrap().unwrap().lane_id, own.lane_id);
    }

    #[test]
    fn a_second_import_adds_only_what_is_new_and_keeps_edits() {
        let store = store();
        store.import_linear(workspace(), false).unwrap();
        let edited = store.update_task(TaskItem { title: "My wording".into(), ..task(&store, "JRD-1") }).unwrap();
        store.rename_project(project(&store, "Norita").id, "Workplace Clarity".into()).unwrap();

        let again = store.import_linear(workspace(), false).unwrap();
        assert_eq!((again.issues, again.skipped, again.links), (0, 5, 0));
        assert_eq!(task(&store, "JRD-1"), edited);

        let more = format!("{}JRD-6,Dev,New one,,Todo,Low,Norita,,2026-11-09T10:00:00.000Z,,,,,,\n", workspace());
        let more = store.import_linear(more, false).unwrap();
        assert_eq!((more.issues, more.skipped), (1, 5));
        assert_eq!(task(&store, "JRD-6").project_id, project(&store, "Workplace Clarity").id);
        assert_eq!(store.projects(true).unwrap().len(), 3);
    }

    #[test]
    fn blocked_by_and_related_become_links() {
        let store = store();
        store.import_linear(workspace(), false).unwrap();
        let links = store.item_links(Some(task_id("JRD-1"))).unwrap();
        let blocks = links.iter().find(|link| link.kind == LinkKind::Blocks).unwrap();
        assert_eq!(
            (blocks.source_item.as_str(), blocks.target_item.as_deref()),
            ("linear-jrd-3", Some("linear-jrd-1"))
        );
        assert!(links.iter().any(|link| link.kind == LinkKind::Relates));
        assert_eq!(store.item_links(Some(task_id("JRD-5"))).unwrap().len(), 1, "its parent");
    }

    #[test]
    fn a_dry_run_and_a_bad_file_write_nothing() {
        let store = store();
        let plan = store.import_linear(workspace(), true).unwrap();
        assert_eq!((plan.dry_run, plan.issues, plan.projects.len()), (true, 5, 3));
        let twice = format!("{}JRD-1,Dev,Again,,Todo,Low,Other,,,,,,,,\n", workspace());
        assert!(store.import_linear(twice, false).is_err());
        assert!(store.import_linear("Summary,Status\nA,Done\n".into(), false).is_err());
        assert!(store.import_linear(String::new(), false).is_err());
        assert!(store.projects(true).unwrap().is_empty());
    }

    #[test]
    fn dates_in_either_form_are_read_and_others_reported() {
        let millis = |text: &str| parse_date(text).map(|date| date.millis);
        assert_eq!(millis("1970-01-02"), Some(86_400_000));
        assert_eq!(millis("2026-11-13T21:55:34.345Z"), Some(1_794_606_934_000));
        assert_eq!(millis("Fri Nov 13 2026 21:55:34 GMT+0000 (GMT)"), Some(1_794_606_934_000));
        assert_eq!(millis("2026-11-13T23:55:34+02:00"), Some(1_794_606_934_000));
        assert_eq!(parse_date("Fri Nov 13 2026 23:00:00 GMT-0500 (EST)").unwrap().day, "2026-11-13");
        assert!(["", "soon", "2026-13-40", "é"].iter().all(|text| parse_date(text).is_none()));

        let store = store();
        let csv = format!("{HEADER}JRD-1,Dev,A,,Todo,Low,P,,2026-11-01,,,soon,,,\n");
        let summary = store.import_linear(csv, true).unwrap();
        assert_eq!(summary.warnings, ["1 dates couldn't be read: JRD-1 (due date: soon)"]);
    }
}
