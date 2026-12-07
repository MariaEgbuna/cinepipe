import sys
import os
from datetime import datetime
import psycopg2

# What this script does
#   Movie watches are logged in the app, so Supabase is where they start.
#   Each run copies them from Supabase down to the local database (the
#   backup copy), then sends everything else from local up to Supabase.
#   Series watches, and the titles themselves, still start locally.
#
#   python py/sync_supabase.py            run the sync
#   python py/sync_supabase.py --check    only compare movie watches on both
#                                         sides and report. Changes nothing.

# ==============================================================
# CONFIGURATION
# ==============================================================

def load_secrets(path="~/.psql_secrets.env"):
    """
    Reads simple KEY=VALUE (or export KEY=VALUE) lines from the secrets
    file into a dictionary, without needing bash to source it first.
    """
    secrets = {}
    filepath = os.path.expanduser(path)

    if not os.path.exists(filepath):
        print(f"Error: secrets file not found at {filepath}")
        sys.exit(1)

    with open(filepath) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[len("export "):]
            if "=" not in line:
                continue
            key, _, value = line.partition("=")
            secrets[key.strip()] = value.strip().strip('"').strip("'")

    return secrets


secrets = load_secrets()

LOCAL_PARAMS = {
    "dbname": "cinepipe",
    "user": "postgres",
    "password": secrets.get("LOCAL_PASSWORD"),
    "host": "localhost",
    "port": "5432",
    "options": "-c search_path=watchlogs,registry,archive,public"
}

SUPABASE_PARAMS = {
    "dbname": "postgres",
    "user": secrets.get("SUPABASE_USER"),
    "password": secrets.get("SUPABASE_PASSWORD"),
    "host": secrets.get("SUPABASE_HOST"),
    "port": "5432",
    "options": "-c search_path=watchlogs,registry,archive,public"
}

if not LOCAL_PARAMS["password"] or not SUPABASE_PARAMS["password"]:
    print("Error: LOCAL_PASSWORD or SUPABASE_PASSWORD missing from ~/.psql_secrets.env")
    sys.exit(1)


# ==============================================================
# TABLE DEFINITIONS: INSERTS / UPDATES
# ==============================================================
# Order matters: metadata syncs before logs, since a log row
# references a movie_id or series_id by foreign key.
# Movie watches are not in this list: they travel the other way,
# from Supabase to local (see MOVIE_LOG_COLUMNS and copy_movie_logs_down).

SYNC_TABLES = [
    {
        "label": "movie_metadata",
        "source_table": "registry.movie_metadata",
        "target_table": "registry.movie_metadata",
        "pk_columns": ["movie_id"],
        "columns": [
            "movie_id", "movie_code", "title", "year_released", "country",
            "director", "runtime_mins", "genres", "tmdb_id", "log_status",
            "watched_pre_log", "poster_path", "synopsis",
            "last_updated"
        ],
        "watermark_column": "last_updated"
    },
    {
        "label": "series_metadata",
        "source_table": "registry.series_metadata",
        "target_table": "registry.series_metadata",
        "pk_columns": ["series_id"],
        "columns": [
            "series_id", "series_code", "title", "country", "year_released",
            "year_completed", "total_seasons", "total_episodes", "avg_runtime",
            "genres", "platform", "status", "seasons_pre_log", "log_status",
            "tmdb_id", "poster_path", "synopsis", "last_updated"
        ],
        "watermark_column": "last_updated"
    },
    {
        "label": "series_log",
        "source_table": "watchlogs.series_log",
        "target_table": "watchlogs.series_log",
        "pk_columns": ["log_id"],
        "columns": [
            "log_id", "series_id", "start_date", "end_date", "season_no",
            "total_episodes", "episodes_watched", "days_to_finish", "watch_type",
            "watch_status", "device", "is_rewatch", "rating", "score_verdict",
            "review", "last_updated"
        ],
        "watermark_column": "last_updated"
    }
]


# ==============================================================
# MOVIE WATCHES: SUPABASE TO LOCAL
# ==============================================================

MOVIE_LOG_COLUMNS = [
    "log_id", "movie_id", "start_date", "end_date", "days_to_finish",
    "is_rewatch", "watch_status", "device", "watch_pace", "rating",
    "score_verdict", "review", "last_updated"
]

# last_updated is left out when comparing, because each side sets its own
COMPARE_COLUMNS = MOVIE_LOG_COLUMNS[:-1]

DOWN_LOGS = "movie_log_from_supabase"
DOWN_DELETIONS = "movie_deletions_from_supabase"


# ==============================================================
# TABLE DEFINITIONS: DELETIONS
# ==============================================================
# Sourced from your existing archive.metadata_audit and
# archive.log_audit tables, no new triggers needed.
# content_type ('movie' or 'series') decides which real table
# and primary key column the deletion applies to on Supabase.

METADATA_TYPE_MAP = {
    "movie": {"table": "registry.movie_metadata", "pk_column": "movie_id"},
    "series": {"table": "registry.series_metadata", "pk_column": "series_id"}
}

LOG_TYPE_MAP = {
    "movie": {"table": "watchlogs.movie_log"},
    "series": {"table": "watchlogs.series_log"}
}


def sync_metadata_deletions(local_conn, supabase_conn):
    """
    Reads new rows from archive.metadata_audit since the last watermark,
    and deletes the matching row (by movie_id or series_id) on Supabase.
    Runs AFTER log deletions, so nothing on Supabase is left pointing
    at a metadata row that's about to disappear.
    """
    label = "metadata_deletions"
    local_cur = local_conn.cursor()
    supabase_cur = supabase_conn.cursor()

    try:
        local_cur.execute(
            "SELECT last_synced FROM public.sync_state WHERE table_name = %s;",
            (label,)
        )
        result = local_cur.fetchone()
        watermark = result[0] if result else datetime(1970, 1, 1)

        local_cur.execute("""
            SELECT entity_id, content_type, deleted_at
            FROM archive.metadata_audit
            WHERE deleted_at > %s
            ORDER BY deleted_at ASC;
        """, (watermark,))
        rows = local_cur.fetchall()

        if not rows:
            print(f"[{label}] No deletions since last sync.")
            return

        for entity_id, content_type, deleted_at in rows:
            mapping = METADATA_TYPE_MAP.get(content_type)
            if not mapping:
                print(f"[{label}] Skipped unknown content_type '{content_type}'.")
                continue
            supabase_cur.execute(
                f"DELETE FROM {mapping['table']} WHERE {mapping['pk_column']} = %s;",
                (entity_id,)
            )
        supabase_conn.commit()

        newest_watermark = max(row[2] for row in rows)
        local_cur.execute("""
            INSERT INTO public.sync_state (table_name, last_synced)
            VALUES (%s, %s)
            ON CONFLICT (table_name) DO UPDATE SET last_synced = EXCLUDED.last_synced;
        """, (label, newest_watermark))
        local_conn.commit()

        print(f"[{label}] Deleted {len(rows)} row(s) on Supabase. Watermark advanced to {newest_watermark}.")

    except Exception as e:
        supabase_conn.rollback()
        local_conn.rollback()
        print(f"[{label}] Sync FAILED: {e}")

    finally:
        local_cur.close()
        supabase_cur.close()


def sync_log_deletions(local_conn, supabase_conn):
    """
    Reads new rows from archive.log_audit since the last watermark,
    and deletes the matching series row (by log_id) on Supabase. Movie
    watches are skipped: those are deleted in the app, and
    copy_movie_logs_down brings the deletion here. Runs BEFORE
    metadata deletions, so a log row is never left pointing at a
    metadata row that no longer exists.
    """
    label = "log_deletions"
    local_cur = local_conn.cursor()
    supabase_cur = supabase_conn.cursor()

    try:
        local_cur.execute(
            "SELECT last_synced FROM public.sync_state WHERE table_name = %s;",
            (label,)
        )
        result = local_cur.fetchone()
        watermark = result[0] if result else datetime(1970, 1, 1)

        local_cur.execute("""
            SELECT log_id, content_type, deleted_at
            FROM archive.log_audit
            WHERE deleted_at > %s AND content_type = 'series'
            ORDER BY deleted_at ASC;
        """, (watermark,))
        rows = local_cur.fetchall()

        if not rows:
            print(f"[{label}] No deletions since last sync.")
            return

        for log_id, content_type, deleted_at in rows:
            mapping = LOG_TYPE_MAP.get(content_type)
            if not mapping:
                print(f"[{label}] Skipped unknown content_type '{content_type}'.")
                continue
            supabase_cur.execute(
                f"DELETE FROM {mapping['table']} WHERE log_id = %s;",
                (log_id,)
            )
        supabase_conn.commit()

        newest_watermark = max(row[2] for row in rows)
        local_cur.execute("""
            INSERT INTO public.sync_state (table_name, last_synced)
            VALUES (%s, %s)
            ON CONFLICT (table_name) DO UPDATE SET last_synced = EXCLUDED.last_synced;
        """, (label, newest_watermark))
        local_conn.commit()

        print(f"[{label}] Deleted {len(rows)} row(s) on Supabase. Watermark advanced to {newest_watermark}.")

    except Exception as e:
        supabase_conn.rollback()
        local_conn.rollback()
        print(f"[{label}] Sync FAILED: {e}")

    finally:
        local_cur.close()
        supabase_cur.close()


# ==============================================================
# SYNC LOGIC: INSERTS / UPDATES
# ==============================================================

def build_upsert_sql(target_table, columns, pk_columns):
    col_list = ", ".join(columns)
    placeholders = ", ".join(["%s"] * len(columns))
    update_cols = [c for c in columns if c not in pk_columns]
    update_clause = ", ".join([f"{c} = EXCLUDED.{c}" for c in update_cols])
    pk_list = ", ".join(pk_columns)

    return f"""
        INSERT INTO {target_table} ({col_list})
        VALUES ({placeholders})
        ON CONFLICT ({pk_list}) DO UPDATE SET {update_clause};
    """


def sync_table(local_conn, supabase_conn, table_config):
    label = table_config["label"]
    source_table = table_config["source_table"]
    target_table = table_config["target_table"]
    columns = table_config["columns"]
    pk_columns = table_config["pk_columns"]
    watermark_column = table_config["watermark_column"]

    local_cur = local_conn.cursor()
    supabase_cur = supabase_conn.cursor()

    try:
        local_cur.execute(
            "SELECT last_synced FROM public.sync_state WHERE table_name = %s;",
            (label,)
        )
        result = local_cur.fetchone()
        watermark = result[0] if result else datetime(1970, 1, 1)

        col_list = ", ".join(columns)
        local_cur.execute(f"""
            SELECT {col_list}
            FROM {source_table}
            WHERE {watermark_column} > %s
            ORDER BY {watermark_column} ASC;
        """, (watermark,))
        rows = local_cur.fetchall()

        if not rows:
            print(f"[{label}] No changes since last sync.")
            return

        upsert_sql = build_upsert_sql(target_table, columns, pk_columns)

        # Tell the log trigger on Supabase this is a copy, so it keeps the
        # rewatch flag exactly as it was sent. Lasts until the commit below.
        supabase_cur.execute("SELECT set_config('cinepipe.syncing', 'on', true);")
        watermark_idx = columns.index(watermark_column)

        for row_data in rows:
            supabase_cur.execute(upsert_sql, row_data)
        supabase_conn.commit()

        newest_watermark = max(row_data[watermark_idx] for row_data in rows)
        local_cur.execute("""
            INSERT INTO public.sync_state (table_name, last_synced)
            VALUES (%s, %s)
            ON CONFLICT (table_name) DO UPDATE SET last_synced = EXCLUDED.last_synced;
        """, (label, newest_watermark))
        local_conn.commit()

        print(f"[{label}] Synced {len(rows)} row(s). Watermark advanced to {newest_watermark}.")

    except Exception as e:
        supabase_conn.rollback()
        local_conn.rollback()
        print(f"[{label}] Sync FAILED: {e}")

    finally:
        local_cur.close()
        supabase_cur.close()



# ==============================================================
# SYNC LOGIC: MOVIE WATCHES, SUPABASE TO LOCAL
# ==============================================================

def get_watermark(local_cur, label):
    local_cur.execute(
        "SELECT last_synced FROM public.sync_state WHERE table_name = %s;",
        (label,)
    )
    result = local_cur.fetchone()
    return result[0] if result else None


def set_watermark(local_cur, label, value):
    local_cur.execute("""
        INSERT INTO public.sync_state (table_name, last_synced)
        VALUES (%s, %s)
        ON CONFLICT (table_name) DO UPDATE SET last_synced = EXCLUDED.last_synced;
    """, (label, value))


def move_counter_forward(cur, table, key):
    """
    Moves a table's id counter up to its highest id, never down. Rows copied
    in with their own ids do not move the counter, and the next new row
    would reuse an id that is taken ("duplicate key").
    """
    cur.execute(f"SELECT pg_get_serial_sequence('{table}', '{key}');")
    sequence = cur.fetchone()[0]
    cur.execute(f"SELECT MAX({key}) FROM {table};")
    highest = cur.fetchone()[0]
    if highest is None:
        return
    cur.execute(f"SELECT last_value, is_called FROM {sequence};")
    last_value, is_called = cur.fetchone()
    if highest > (last_value if is_called else 0):
        cur.execute("SELECT setval(%s, %s);", (sequence, highest))


def copy_movie_logs_down(local_conn, supabase_conn):
    """
    Copies movie watches that were added, changed or deleted in the app
    from Supabase to the local database, keeping the same log ids.
    Deletions go first. A watch that is on Supabase but missing here (for
    example one restored from the recycle bin) is copied too. Runs BEFORE
    the metadata is sent up, because a movie's log_status comes from its
    watches.
    """
    label = "movie_log (Supabase to local)"
    local_cur = local_conn.cursor()
    supabase_cur = supabase_conn.cursor()

    try:
        # --- deletions made in the app
        supabase_cur.execute("""
            SELECT MAX(deleted_at) FROM archive.log_audit WHERE content_type = 'movie';
        """)
        newest_deletion = supabase_cur.fetchone()[0]
        deleted_mark = get_watermark(local_cur, DOWN_DELETIONS)

        deleted_ids = []
        if deleted_mark is None:
            # First run: deletions before now were made before the switch.
            # They never need copying down, so start counting from here.
            set_watermark(
                local_cur, DOWN_DELETIONS, newest_deletion or datetime(1970, 1, 1)
            )
            print(f"[{label}] First run: deletions from now on will be copied down.")
        else:
            supabase_cur.execute("""
                SELECT log_id, deleted_at
                FROM archive.log_audit
                WHERE content_type = 'movie' AND deleted_at > %s
                ORDER BY deleted_at ASC;
            """, (deleted_mark,))
            deletions = supabase_cur.fetchall()
            for log_id, _ in deletions:
                local_cur.execute(
                    "DELETE FROM watchlogs.movie_log WHERE log_id = %s;", (log_id,)
                )
                deleted_ids.append(log_id)
            if deletions:
                set_watermark(local_cur, DOWN_DELETIONS, max(d[1] for d in deletions))

        # --- new and changed watches
        mark = get_watermark(local_cur, DOWN_LOGS) or datetime(1970, 1, 1)
        col_list = ", ".join(MOVIE_LOG_COLUMNS)
        supabase_cur.execute(f"""
            SELECT {col_list}
            FROM watchlogs.movie_log
            WHERE last_updated > %s
            ORDER BY last_updated ASC;
        """, (mark,))
        changed = supabase_cur.fetchall()

        # A watch that is on Supabase but missing here comes too, even if its
        # last_updated is old. That is how a restored watch arrives.
        local_cur.execute("SELECT log_id FROM watchlogs.movie_log;")
        have = {r[0] for r in local_cur.fetchall()}
        supabase_cur.execute(f"""
            SELECT {col_list}
            FROM watchlogs.movie_log
            WHERE last_updated <= %s;
        """, (mark,))
        rows = changed + [r for r in supabase_cur.fetchall() if r[0] not in have]

        if rows:
            # a copy: keep the rewatch flag exactly as it was sent
            local_cur.execute("SELECT set_config('cinepipe.syncing', 'on', true);")
            upsert_sql = build_upsert_sql(
                "watchlogs.movie_log", MOVIE_LOG_COLUMNS, ["log_id"]
            )
            for row_data in rows:
                local_cur.execute(upsert_sql, row_data)
            # only the changed ones move the mark, never a restored old one
            if changed:
                set_watermark(local_cur, DOWN_LOGS, max(r[-1] for r in changed))

        move_counter_forward(local_cur, "watchlogs.movie_log", "log_id")
        local_conn.commit()

        # the app adds watches on Supabase, so its counter must stay ahead too
        move_counter_forward(supabase_cur, "watchlogs.movie_log", "log_id")
        supabase_conn.commit()

        print(
            f"[{label}] Copied {len(rows)} watch(es), "
            f"deleted {len(deleted_ids)} here."
        )

    except Exception as e:
        supabase_conn.rollback()
        local_conn.rollback()
        print(f"[{label}] Sync FAILED: {e}")

    finally:
        local_cur.close()
        supabase_cur.close()


def check_movie_logs(local_conn, supabase_conn):
    """
    Read-only. Compares the movie watches on both sides and says whether it
    is safe to treat Supabase as the main copy. Changes nothing.
    """
    col_list = ", ".join(COMPARE_COLUMNS)
    query = f"SELECT {col_list} FROM watchlogs.movie_log ORDER BY log_id;"
    local_cur = local_conn.cursor()
    supabase_cur = supabase_conn.cursor()
    local_cur.execute(query)
    local_rows = {r[0]: r for r in local_cur.fetchall()}
    supabase_cur.execute(query)
    online_rows = {r[0]: r for r in supabase_cur.fetchall()}
    local_cur.close()
    supabase_cur.close()

    only_local = sorted(set(local_rows) - set(online_rows))
    only_online = sorted(set(online_rows) - set(local_rows))
    different = sorted(
        i for i in set(local_rows) & set(online_rows) if local_rows[i] != online_rows[i]
    )

    print(f"Movie watches: {len(local_rows)} local, {len(online_rows)} on Supabase.")
    print(f"  Only on Supabase (will be copied down): {len(only_online)}")
    print(f"  Only local (not on Supabase): {len(only_local)} {only_local[:15]}")
    print(f"  On both, but different: {len(different)} {different[:15]}")
    for log_id in different[:5]:
        print(f"    log {log_id}:")
        for name, here, there in zip(COMPARE_COLUMNS, local_rows[log_id], online_rows[log_id]):
            if here != there:
                print(f"      {name}: local {here!r}, Supabase {there!r}")

    if only_local or different:
        print("NOT READY. Local has watches that Supabase does not, or they differ.")
        print("Run the old sync first (it sends them up), or tell me about these ids.")
    else:
        print("READY. Every local movie watch is on Supabase and matches.")


def main():
    try:
        local_conn = psycopg2.connect(**LOCAL_PARAMS)
    except Exception as e:
        print(f"Could not connect to cinepipe: {e}")
        sys.exit(1)

    try:
        supabase_conn = psycopg2.connect(**SUPABASE_PARAMS)
    except Exception as e:
        print(f"Could not connect to Supabase: {e}")
        local_conn.close()
        sys.exit(1)

    if "--check" in sys.argv:
        check_movie_logs(local_conn, supabase_conn)
        local_conn.close()
        supabase_conn.close()
        return

    # Movie watches first, from Supabase down: the titles' log_status
    # depends on them, and it is sent up with the metadata below
    copy_movie_logs_down(local_conn, supabase_conn)

    # New rows and edits, metadata before logs
    for table_config in SYNC_TABLES:
        sync_table(local_conn, supabase_conn, table_config)

    # Deletions last, logs before metadata, the reverse order,
    # so nothing on Supabase is left referencing something already gone
    sync_log_deletions(local_conn, supabase_conn)
    sync_metadata_deletions(local_conn, supabase_conn)

    local_conn.close()
    supabase_conn.close()
    print("Weekly sync complete.")


if __name__ == "__main__":
    main()