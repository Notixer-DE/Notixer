use crate::api::{ApiError, stmt, text_array, valid_id};
use sea_orm::{ConnectionTrait, DatabaseConnection, DatabaseTransaction, TransactionTrait};
use std::{
    path::{Path, PathBuf},
    time::Duration,
};
use tokio::{
    fs,
    time::{MissedTickBehavior, interval},
};
use uuid::Uuid;

const BATCH: usize = 256;
const TEMP_GRACE: Duration = Duration::from_secs(3600);

pub(crate) fn start(db: DatabaseConnection, root: PathBuf) {
    tokio::spawn(async move {
        let mut ticker = interval(Duration::from_secs(3600));
        ticker.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            ticker.tick().await;
            if let Err(error) = sweep(&db, &root).await {
                tracing::warn!(?error, "blob cleanup will retry on its next pass");
            }
        }
    });
}

async fn sweep(db: &DatabaseConnection, root: &Path) -> Result<(), ApiError> {
    expire_database_rows(db).await?;
    let mut entries = fs::read_dir(root).await?;
    while let Some(entry) = entries.next_entry().await? {
        let filename = entry.file_name();
        let Some(name) = filename.to_str() else {
            continue;
        };
        let kind = entry.file_type().await?;
        if kind.is_file() && staged_upload_name(name) && old_file(&entry).await {
            remove_file(&entry.path()).await?;
        } else if kind.is_dir()
            && Uuid::parse_str(name).is_ok_and(|uuid| uuid.to_string() == name)
            && let Err(error) = sweep_account(db, name, &entry.path()).await
        {
            tracing::warn!(?error, "could not finish blob cleanup for an account");
        }
    }
    Ok(())
}

fn staged_upload_name(name: &str) -> bool {
    name.strip_prefix(".upload-")
        .and_then(|s| s.strip_suffix(".tmp"))
        .is_some_and(|s| Uuid::parse_str(s).is_ok_and(|uuid| uuid.to_string() == s))
}

async fn old_file(entry: &fs::DirEntry) -> bool {
    entry
        .metadata()
        .await
        .ok()
        .and_then(|metadata| metadata.modified().ok())
        .and_then(|modified| modified.elapsed().ok())
        .is_some_and(|age| age >= TEMP_GRACE)
}

async fn try_lock(
    db: &DatabaseConnection,
    account: &str,
) -> Result<Option<DatabaseTransaction>, ApiError> {
    let tx = db.begin().await?;
    let row = tx
        .query_one_raw(stmt(
            "SELECT id FROM accounts WHERE id=$1::uuid FOR UPDATE SKIP LOCKED",
            vec![account.to_owned().into()],
        ))
        .await?;
    Ok(row.map(|_| tx))
}

async fn expire_database_rows(db: &DatabaseConnection) -> Result<(), ApiError> {
    let mut after = Uuid::nil().to_string();
    loop {
        let accounts = db
            .query_all_raw(stmt(
                "SELECT a.id::text AS id FROM accounts a WHERE a.id > $1::uuid
               AND EXISTS (SELECT 1 FROM blobs b
                 WHERE b.account_id=a.id AND b.last_requested_at < now() - interval '7 days'
                   AND NOT EXISTS (SELECT 1 FROM revision_blobs r
                     WHERE r.account_id=b.account_id AND r.blob_id=b.id))
               ORDER BY a.id LIMIT $2",
                vec![after.clone().into(), (BATCH as i64).into()],
            ))
            .await?;
        if accounts.is_empty() {
            return Ok(());
        }
        for account in accounts {
            after = account.try_get("", "id")?;
            if let Err(error) = expire_account_rows(db, &after).await {
                tracing::warn!(?error, "could not reclaim expired blob metadata");
            }
        }
    }
}

async fn expire_account_rows(db: &DatabaseConnection, account: &str) -> Result<(), ApiError> {
    for _ in 0..16 {
        let Some(tx) = try_lock(db, account).await? else {
            break;
        };
        let row = tx.query_one_raw(stmt(
            "WITH candidates AS (
                SELECT id FROM blobs b
                WHERE account_id=$1::uuid AND last_requested_at < now() - interval '7 days'
                  AND NOT EXISTS (
                    SELECT 1 FROM revision_blobs r WHERE r.account_id=b.account_id AND r.blob_id=b.id
                  )
                ORDER BY last_requested_at LIMIT $2
             ), expired AS (
                DELETE FROM blobs b USING candidates c
                WHERE b.account_id=$1::uuid AND b.id=c.id
                RETURNING b.bytes
             ), refunded AS (
                UPDATE accounts
                   SET used_bytes=GREATEST(0, used_bytes-(SELECT sum(bytes) FROM expired))
                 WHERE id=$1::uuid AND EXISTS (SELECT 1 FROM expired)
             ) SELECT count(*) AS count FROM expired",
            vec![account.to_owned().into(), (BATCH as i64).into()],
        )).await?;
        let count = row
            .map(|value| value.try_get::<i64>("", "count"))
            .transpose()?
            .unwrap_or(0);
        tx.commit().await?;
        if count < BATCH as i64 {
            break;
        }
    }

    Ok(())
}

async fn sweep_account(
    db: &DatabaseConnection,
    account: &str,
    directory: &Path,
) -> Result<(), ApiError> {
    if db
        .query_one_raw(stmt(
            "SELECT id FROM accounts WHERE id=$1::uuid",
            vec![account.to_owned().into()],
        ))
        .await?
        .is_none()
    {
        match fs::remove_dir_all(directory).await {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            result => result?,
        }
        return Ok(());
    }
    // Rows are removed and quota is refunded before disk cleanup. Check under
    // the same account lock again before deleting a file to protect new uploads.
    let mut shards = fs::read_dir(directory).await?;
    while let Some(shard) = shards.next_entry().await? {
        let filename = shard.file_name();
        let Some(prefix) = filename.to_str() else {
            continue;
        };
        if prefix.len() != 2
            || !prefix
                .bytes()
                .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
            || !shard.file_type().await?.is_dir()
        {
            continue;
        }
        let mut files = fs::read_dir(shard.path()).await?;
        let mut ids = Vec::with_capacity(BATCH);
        while let Some(file) = files.next_entry().await? {
            let name = file.file_name();
            let Some(id) = name.to_str() else { continue };
            if valid_id(id)
                && id.starts_with(prefix)
                && file.file_type().await?.is_file()
                && old_file(&file).await
            {
                ids.push(id.to_owned());
                if ids.len() == BATCH {
                    remove_orphans(db, account, &shard.path(), &ids).await?;
                    ids.clear();
                }
            }
        }
        if !ids.is_empty() {
            remove_orphans(db, account, &shard.path(), &ids).await?;
        }
    }
    Ok(())
}

async fn remove_orphans(
    db: &DatabaseConnection,
    account: &str,
    shard: &Path,
    ids: &[String],
) -> Result<(), ApiError> {
    let Some(tx) = try_lock(db, account).await? else {
        return Ok(());
    };
    let live = tx
        .query_all_raw(stmt(
            "SELECT id FROM blobs WHERE account_id=$1::uuid AND id=ANY($2::text[])",
            vec![account.to_owned().into(), text_array(ids)],
        ))
        .await?
        .into_iter()
        .map(|row| row.try_get::<String>("", "id"))
        .collect::<Result<std::collections::HashSet<_>, _>>()?;
    for id in ids.iter().filter(|id| !live.contains(*id)) {
        remove_file(&shard.join(id)).await?;
    }
    tx.commit().await?;
    Ok(())
}

async fn remove_file(path: &Path) -> std::io::Result<()> {
    match fs::remove_file(path).await {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

#[cfg(test)]
mod tests {
    use super::staged_upload_name;

    #[test]
    fn cleanup_recognizes_only_its_own_staged_uploads() {
        assert!(staged_upload_name(
            ".upload-18bf66ff-d965-42db-9c75-8c77489d2d56.tmp"
        ));
        assert!(!staged_upload_name("notes.tmp"));
        assert!(!staged_upload_name(
            ".upload-18bf66ff-d965-42db-9c75-8c77489d2d56.zip"
        ));
    }
}
