# System Audit and Operational Logging

This document covers how the database protects itself: the recycle bin that captures deleted rows, how to restore them, and how to check that every trigger is in place. For everything else, see the [full documentation](database-documentation.md).

---

## 1. The Recycle Bin

When a row is deleted from one of the four main tables, the `fn_audit_deletions` trigger fires and saves the full row as a JSONB object in the `archive` schema. This means no deletion is truly permanent: the original record can always be rebuilt exactly as it was.

| Deleted from | Saved in | What is stored |
|---|---|---|
| `series_metadata`, `movie_metadata` | `archive.metadata_audit` | `entity_id` (the series or movie id), `content_type` (series or movie), `deleted_at`, `deleted_by`, and the full row in `original_data` |
| `series_log`, `movie_log` | `archive.log_audit` | `log_id`, `entity_id`, `content_type`, `deleted_at`, `deleted_by`, and the full row in `row_data` |

Watches are deleted in the app. To remove a title, `remove_metadata` is the safe way: it refuses if the title has an `Ongoing` log, and a series or movie that still has any logs cannot be deleted until its logs are gone.

---

## 2. Restoring a Deleted Record

If you use Supabase, restore there (in the SQL Editor). A restore done only on the laptop is undone by the next sync. The local bin also gets a copy of anything the sync removes from the laptop.

Each query below reads the saved JSONB back into the table's row type with `jsonb_populate_record`. Replace `[ID]` (a series or movie id) or `[LOG_ID]` with the real number.

```sql
-- A series
INSERT INTO registry.series_metadata
SELECT * FROM jsonb_populate_record(
    NULL::registry.series_metadata,
    (SELECT original_data FROM archive.metadata_audit
     WHERE entity_id = [ID] AND content_type = 'series' LIMIT 1));

-- A movie
INSERT INTO registry.movie_metadata
SELECT * FROM jsonb_populate_record(
    NULL::registry.movie_metadata,
    (SELECT jsonb_build_object('watched_pre_log', FALSE) || original_data
     FROM archive.metadata_audit
     WHERE entity_id = [ID] AND content_type = 'movie' LIMIT 1));

-- A series log
INSERT INTO watchlogs.series_log
SELECT * FROM jsonb_populate_record(
    NULL::watchlogs.series_log,
    (SELECT row_data FROM archive.log_audit
     WHERE log_id = [LOG_ID] AND content_type = 'series' LIMIT 1));

-- A movie log
INSERT INTO watchlogs.movie_log
SELECT * FROM jsonb_populate_record(
    NULL::watchlogs.movie_log,
    (SELECT row_data FROM archive.log_audit
     WHERE log_id = [LOG_ID] AND content_type = 'movie' LIMIT 1));
```

The restored row has all its original values, including the genre list. The audit row itself is kept as a permanent record of the deletion.

To empty the recycle bin for good: `TRUNCATE TABLE archive.log_audit, archive.metadata_audit;`

Three things to remember:

- **Restore the title before its logs.** A log cannot be put back until the series or movie it belongs to exists again.
- **Emptying the recycle bin is permanent.** After that, nothing can be restored.
- **Restoring the same row twice.** If a row has been deleted, restored and deleted again, the bin holds one snapshot for each deletion. `deleted_at` tells them apart.

### Try it: delete a log and bring it back

This walkthrough uses a log of your own, so run it on test data (the sample data is perfect for this).

1. Find a finished log and note its `log_id`:

```sql
SELECT log_id, series_id, season_no, rating FROM watchlogs.series_log WHERE watch_status = 'Finished';
```

2. Delete it, then look in the recycle bin:

```sql
DELETE FROM watchlogs.series_log WHERE log_id = 9;   -- use your log_id

SELECT log_id, content_type, row_data->>'rating' AS rating
FROM archive.log_audit WHERE log_id = 9;
```

3. Restore it with the series log query above:

```sql
INSERT INTO watchlogs.series_log
SELECT * FROM jsonb_populate_record(
    NULL::watchlogs.series_log,
    (SELECT row_data FROM archive.log_audit WHERE log_id = 9 AND content_type = 'series' LIMIT 1)
);
```

4. Check that the log is back, with the same rating and verdict, and that the recycle bin still holds its snapshot:

```sql
SELECT log_id, season_no, watch_status, rating, score_verdict FROM watchlogs.series_log WHERE log_id = 9;
```

---

## 3. Trigger Health Check

You can verify that all triggers are correctly attached to their tables by querying `information_schema.triggers`. This is useful after any schema change or if you suspect a trigger isn't firing.

```sql
SELECT
    event_object_schema AS schema_name,
    event_object_table  AS table_name,
    trigger_name,
    event_manipulation  AS event
FROM information_schema.triggers
WHERE trigger_schema IN ('registry', 'watchlogs', 'public')
ORDER BY schema_name, table_name, trigger_name, event;
```

A healthy database returns 20 rows. That is 11 triggers, and a trigger that fires on several events shows one row for each:

| Table | Trigger | Fires on |
|---|---|---|
| `public.dates_table` | `trg_clean_dates` | insert, update |
| `registry.series_metadata` | `trg_process_series_metadata` | insert, update |
| `registry.series_metadata` | `trg_audit_series_metadata` | delete |
| `registry.movie_metadata` | `trg_process_movie_metadata` | insert, update |
| `registry.movie_metadata` | `trg_audit_movie_metadata` | delete |
| `watchlogs.series_log` | `trg_process_series_log` | insert, update |
| `watchlogs.series_log` | `trg_sync_series_status` | insert, update, delete |
| `watchlogs.series_log` | `trg_audit_series_log` | delete |
| `watchlogs.movie_log` | `trg_process_movie_log` | insert, update |
| `watchlogs.movie_log` | `trg_sync_movie_status` | insert, update, delete |
| `watchlogs.movie_log` | `trg_audit_movie_log` | delete |

If a trigger is missing, it was either not installed or was accidentally dropped. Run its `CREATE TRIGGER` statement again from `3-triggers.sql`. Don't run the whole file a second time, because the triggers that already exist would cause errors.
