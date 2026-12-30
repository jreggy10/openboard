//! Comments on work items, by the person and by agents.
//!
//! This fork's own feature, so it keeps clear of the original's schema: the table isn't one of
//! `db::MIGRATIONS` and doesn't move `user_version`. A number taken here would be taken again by the
//! original's next migration, and its other changes would then be skipped. For the same reason the
//! export carries `comments` without a new `VERSION`: files without them, and apps that don't know
//! them, keep working.

use rusqlite::{Connection, OptionalExtension, Row, params};
use serde::{Deserialize, Serialize};

use crate::db;
use crate::error::CoreError;
use crate::model::required_text;
use crate::store::ProjectStore;

/// Something said about a work item. `author` is empty for the person using the app, like
/// `TaskChange::actor`, and an agent's name otherwise.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Comment {
    pub id: String,
    pub task_id: String,
    pub author: String,
    /// Markdown, like notes.
    pub body: String,
    pub created_at: i64,
    /// When the body last changed; `None` as written.
    #[serde(default)]
    pub edited_at: Option<i64>,
}

const COLUMNS: &str = "id, task_id, author, body, created_at, edited_at";

/// Makes the table in a store that doesn't have it yet. Looks first, so opening a store that does
/// takes no write lock.
pub(crate) fn prepare(conn: &Connection) -> Result<(), CoreError> {
    let exists = conn
        .query_row("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'comment'", [], |_| Ok(()))
        .optional()?
        .is_some();
    if exists {
        return Ok(());
    }
    conn.execute_batch(
        r"
        CREATE TABLE IF NOT EXISTS comment (
            id          TEXT PRIMARY KEY,
            task_id     TEXT NOT NULL REFERENCES task(id) ON DELETE CASCADE,
            author      TEXT NOT NULL DEFAULT '',
            body        TEXT NOT NULL,
            created_at  INTEGER NOT NULL,
            edited_at   INTEGER
        );
        CREATE INDEX IF NOT EXISTS comment_by_task ON comment (task_id, created_at, id);
        ",
    )?;
    Ok(())
}

fn from_row(row: &Row<'_>) -> rusqlite::Result<Comment> {
    Ok(Comment {
        id: row.get(0)?,
        task_id: row.get(1)?,
        author: row.get(2)?,
        body: row.get(3)?,
        created_at: row.get(4)?,
        edited_at: row.get(5)?,
    })
}

/// Oldest first: of one item, or of all of them.
pub(crate) fn all(conn: &Connection, task_id: Option<&str>) -> Result<Vec<Comment>, CoreError> {
    let mut statement = conn.prepare_cached(&format!(
        "SELECT {COLUMNS} FROM comment WHERE ?1 IS NULL OR task_id = ?1 ORDER BY created_at, id"
    ))?;
    let rows = statement.query_map([task_id], from_row)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

fn one(conn: &Connection, id: &str) -> Result<Comment, CoreError> {
    conn.query_row(&format!("SELECT {COLUMNS} FROM comment WHERE id = ?1"), [id], from_row)
        .optional()?
        .ok_or_else(|| CoreError::not_found(id))
}

fn write(conn: &Connection, comment: &Comment) -> Result<(), CoreError> {
    conn.prepare_cached(&format!(
        "INSERT INTO comment ({COLUMNS}) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT (id) DO UPDATE SET
             task_id = excluded.task_id, author = excluded.author, body = excluded.body,
             created_at = excluded.created_at, edited_at = excluded.edited_at"
    ))?
    .execute(params![
        comment.id,
        comment.task_id,
        comment.author,
        comment.body,
        comment.created_at,
        comment.edited_at
    ])?;
    Ok(())
}

/// Takes in a file's comments; ones whose item isn't here are dropped.
pub(crate) fn load(conn: &Connection, comments: &[Comment]) -> Result<(), CoreError> {
    for comment in comments {
        if !comment.body.trim().is_empty() && db::task(conn, &comment.task_id).is_ok() {
            write(conn, comment)?;
        }
    }
    Ok(())
}

#[cfg_attr(feature = "uniffi", uniffi::export)]
impl ProjectStore {
    /// An item's comments, oldest first.
    pub fn comments(&self, task_id: String) -> Result<Vec<Comment>, CoreError> {
        all(&self.connection(), Some(&task_id))
    }

    /// Adds a comment by whoever this store writes as.
    pub fn add_comment(&self, task_id: String, body: String) -> Result<Comment, CoreError> {
        let body = required_text(&body, "Comment")?;
        let author = self.current_actor();
        let mut connection = self.connection();
        let transaction = db::write(&mut connection)?;
        db::task(&transaction, &task_id)?;
        let comment =
            Comment { id: db::new_id(), task_id, author, body, created_at: db::now_millis(), edited_at: None };
        write(&transaction, &comment)?;
        transaction.commit()?;
        Ok(comment)
    }

    pub fn edit_comment(&self, id: String, body: String) -> Result<Comment, CoreError> {
        let body = required_text(&body, "Comment")?;
        let mut connection = self.connection();
        let transaction = db::write(&mut connection)?;
        let saved = one(&transaction, &id)?;
        if saved.body == body {
            return Ok(saved);
        }
        let comment = Comment { body, edited_at: Some(db::now_millis()), ..saved };
        write(&transaction, &comment)?;
        transaction.commit()?;
        Ok(comment)
    }

    pub fn delete_comment(&self, id: String) -> Result<(), CoreError> {
        let removed = self.connection().execute("DELETE FROM comment WHERE id = ?1", [&id])?;
        if removed == 0 { Err(CoreError::not_found(&id)) } else { Ok(()) }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;
    use crate::model::TaskItem;
    use crate::store::IN_MEMORY;
    use crate::transfer::ImportMode;

    fn store_with_task() -> (Arc<ProjectStore>, TaskItem) {
        let store = ProjectStore::open(IN_MEMORY.into()).unwrap();
        let project = store.create_project("Website".into()).unwrap();
        let lane = store.lanes(project.id).unwrap().remove(1);
        let task = store.create_task(lane.id, "Write".into(), false).unwrap();
        (store, task)
    }

    #[test]
    fn adds_edits_and_deletes_comments() {
        let (store, task) = store_with_task();
        let first = store.add_comment(task.id.clone(), "  First\n".into()).unwrap();
        assert_eq!((first.body.as_str(), first.author.as_str(), first.edited_at), ("First", "", None));
        store.set_actor("claude");
        let second = store.add_comment(task.id.clone(), "Second".into()).unwrap();
        assert_eq!(second.author, "claude");
        assert_eq!(store.comments(task.id.clone()).unwrap().len(), 2);

        // An edit keeps who wrote it and when; saving the same text isn't an edit.
        assert_eq!(store.edit_comment(first.id.clone(), "First".into()).unwrap().edited_at, None);
        let edited = store.edit_comment(first.id.clone(), "Changed".into()).unwrap();
        assert_eq!((edited.author.as_str(), edited.created_at), ("", first.created_at));
        assert!(edited.edited_at.is_some());

        store.delete_comment(second.id.clone()).unwrap();
        assert_eq!(store.comments(task.id.clone()).unwrap(), [edited]);
        assert!(store.delete_comment(second.id).is_err());
        assert!(store.add_comment(task.id.clone(), "  \n ".into()).is_err());
        assert!(store.add_comment("nope".into(), "Hi".into()).is_err());

        // They go with their item.
        store.delete_task(task.id).unwrap();
        assert!(all(&store.connection(), None).unwrap().is_empty());
    }

    #[test]
    fn exports_and_imports_comments() {
        let (store, task) = store_with_task();
        let comment = store.add_comment(task.id.clone(), "Keep me".into()).unwrap();
        let json = store.export_json().unwrap();

        let copy = ProjectStore::open(IN_MEMORY.into()).unwrap();
        copy.import_json(json.clone(), ImportMode::Merge).unwrap();
        assert_eq!(copy.comments(task.id.clone()).unwrap(), std::slice::from_ref(&comment));
        // Replace leaves only what the file has, and importing twice adds nothing.
        copy.add_comment(task.id.clone(), "Extra".into()).unwrap();
        copy.import_json(json.clone(), ImportMode::Replace).unwrap();
        assert_eq!(copy.comments(task.id.clone()).unwrap(), std::slice::from_ref(&comment));

        // A file from before comments still loads.
        let mut old: serde_json::Value = serde_json::from_str(&json).unwrap();
        old.as_object_mut().unwrap().remove("comments");
        copy.import_json(old.to_string(), ImportMode::Merge).unwrap();
        assert_eq!(copy.comments(task.id).unwrap(), [comment]);
    }

    #[test]
    fn adds_the_table_without_moving_the_schema_version() {
        let (store, _) = store_with_task();
        let connection = store.connection();
        let version = |c: &Connection| c.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0)).unwrap();
        assert_eq!(version(&connection) as usize, db::MIGRATIONS.len());
        connection.execute_batch("DROP TABLE comment").unwrap();
        db::prepare(&connection).unwrap();
        assert_eq!(version(&connection) as usize, db::MIGRATIONS.len());
        assert!(all(&connection, None).unwrap().is_empty());
    }
}
