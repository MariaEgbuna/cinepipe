import sys
import os
import psycopg2

# What this script does
#   Supabase is the source of truth. The local database is the backup.
#   Each run makes the local calendar, movies, series and watches match
#   Supabase. Supabase is only read, never changed.
#
#   python py/sync_supabase.py --preview   show what would change, change nothing
#   python py/sync_supabase.py             run the sync
#
#   It saves everything or nothing, and checks that both sides are identical
#   before saving. It stops if it would remove something that looks like it
#   only ever existed on this laptop. After checking the list it prints,
#   --allow-removals lets the removals through.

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


# The tables that are mirrored: (table, id column)
TABLES = [
    ("registry.movie_metadata", "movie_id"),
    ("registry.series_metadata", "series_id"),
    ("watchlogs.movie_log", "log_id"),
    ("watchlogs.series_log", "log_id"),
]

# The recycle bin name for each table, and the title id column of each watch table
KIND = {
    "registry.movie_metadata": "movie",
    "registry.series_metadata": "series",
    "watchlogs.movie_log": "movie",
    "watchlogs.series_log": "series",
}
TITLE_ID = {"watchlogs.movie_log": "movie_id", "watchlogs.series_log": "series_id"}

# Stop if one run would remove more than this from a table
MAX_REMOVALS = 10          # always allowed
MAX_REMOVAL_SHARE = 0.05   # or 5% of the table, whichever is larger

LINES_SHOWN = 20           # changes listed per table


class StopSync(Exception):
    """A safety check failed. Nothing is saved."""


# ==============================================================
# READING
# ==============================================================

def column_names(cur, table):
    schema, name = table.split(".")
    cur.execute("""
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = %s AND table_name = %s
        ORDER BY column_name;
    """, (schema, name))
    return [r[0] for r in cur.fetchall()]


def read_rows(cur, table, key, columns):
    """Returns {id: {column: value}} for a whole table."""
    cur.execute(f"SELECT {', '.join(columns)} FROM {table};")
    rows = (dict(zip(columns, r)) for r in cur.fetchall())
    return {row[key]: row for row in rows}


def read_recycle_bin(cur):
    """What has been deleted on Supabase: TMDB ids of titles, ids of watches."""
    binned = {}
    for kind in ("movie", "series"):
        cur.execute("""
            SELECT original_data->>'tmdb_id' FROM archive.metadata_audit
            WHERE content_type = %s;
        """, (kind,))
        binned[f"registry.{kind}_metadata"] = {int(r[0]) for r in cur.fetchall() if r[0]}
        cur.execute("SELECT log_id FROM archive.log_audit WHERE content_type = %s;", (kind,))
        binned[f"watchlogs.{kind}_log"] = {r[0] for r in cur.fetchall()}
    return binned


# ==============================================================
# COMPARING
# ==============================================================

def compare(local, online):
    """Splits the differences into ids to add, change and remove."""
    added = sorted(set(online) - set(local))
    removed = sorted(set(local) - set(online))
    changed = sorted(i for i in set(local) & set(online) if local[i] != online[i])
    return added, changed, removed


def only_on_this_laptop(table, local, online, binned):
    """
    Local rows that are gone from Supabase and were never deleted there.
    They were probably added on this laptop, so removing them would lose them.
    Titles are matched on TMDB id, so a title that was deleted and added
    again (new id, same TMDB id) is not counted.
    """
    if table in TITLE_ID:  # a watch table
        title = TITLE_ID[table]
        online_keys = {(i, r[title]) for i, r in online.items()}
        return [i for i, r in local.items()
                if (i, r[title]) not in online_keys and i not in binned[table]]
    online_tmdb = {r["tmdb_id"] for r in online.values()}
    return [i for i, r in local.items()
            if r["tmdb_id"] not in online_tmdb and r["tmdb_id"] not in binned[table]]


def describe(table, row, titles):
    """A readable name for one row."""
    if table in TITLE_ID:
        title_table = f"registry.{KIND[table]}_metadata"
        title = titles[title_table].get(row[TITLE_ID[table]], {}).get("title", "?")
        season = f", season {row['season_no']}" if "season_no" in row else ""
        return f"watch {row['log_id']}: {title}{season}"
    key = f"{KIND[table]}_id"
    return f"{row['title']} ({row['year_released']}), ID {row[key]}"


def report(table, local, online, diff, titles):
    added, changed, removed = diff
    lines = [f"  + {describe(table, online[i], titles)}" for i in added]
    time_only = 0
    for i in changed:
        fields = [c for c in online[i] if local[i][c] != online[i][c]]
        if fields == ["last_updated"]:
            time_only += 1  # counted, not listed
            continue
        lines.append(f"  ~ {describe(table, online[i], titles)} [{', '.join(fields)}]")
    print(f"{table}: {len(online)} on Supabase. Add {len(added)}, "
          f"change {len(changed) - time_only}, remove {len(removed)}.")
    if time_only:
        print(f"  ({time_only} more differ only in their 'last updated' time)")
    lines += [f"  - {describe(table, local[i], titles)}" for i in removed]
    for line in lines[:LINES_SHOWN]:
        print(line)
    if len(lines) > LINES_SHOWN:
        print(f"  ... and {len(lines) - LINES_SHOWN} more")


# ==============================================================
# WRITING (local database only)
# ==============================================================

def save_to_local_bin(cur, table, key, ids):
    """Keeps a copy of anything about to leave the laptop for good."""
    if not ids:
        return
    kind = KIND[table]
    if table in TITLE_ID:
        cur.execute(f"""
            INSERT INTO archive.log_audit (log_id, entity_id, content_type, row_data)
            SELECT log_id, {TITLE_ID[table]}, %s, to_jsonb(t)
            FROM {table} AS t WHERE {key} = ANY(%s);
        """, (kind, ids))
    else:
        cur.execute(f"""
            INSERT INTO archive.metadata_audit (entity_id, content_type, original_data)
            SELECT {key}, %s, to_jsonb(t)
            FROM {table} AS t WHERE {key} = ANY(%s);
        """, (kind, ids))


def add_missing_dates(local_cur, online_cur):
    """Watches point at the calendar, so missing dates are copied first."""
    columns = column_names(online_cur, "public.dates_table")
    online = read_rows(online_cur, "public.dates_table", "date_key", columns)
    local_cur.execute("SELECT date_key FROM public.dates_table;")
    have = {r[0] for r in local_cur.fetchall()}
    missing = [online[d] for d in sorted(set(online) - have)]
    marks = ", ".join(["%s"] * len(columns))
    for row in missing:
        local_cur.execute(
            f"INSERT INTO public.dates_table ({', '.join(columns)}) VALUES ({marks});",
            [row[c] for c in columns])
    print(f"Calendar: {len(missing)} date(s) to add.")


def move_counter_forward(cur, table, key):
    """Keeps a local id counter at or above the highest id. Never moves back."""
    cur.execute("SELECT pg_get_serial_sequence(%s, %s);", (table, key))
    sequence = cur.fetchone()[0]
    cur.execute(f"SELECT MAX({key}) FROM {table};")
    highest = cur.fetchone()[0]
    if highest is None:
        return
    cur.execute(f"SELECT last_value, is_called FROM {sequence};")
    last_value, is_called = cur.fetchone()
    if highest > (last_value if is_called else 0):
        cur.execute("SELECT setval(%s, %s);", (sequence, highest))


# ==============================================================
# THE SYNC
# ==============================================================

def sync(local_cur, online_cur, allow_removals):
    """Does all the work inside one local transaction. The caller saves it."""
    # Copy rows exactly as they are: no triggers on this laptop run for this
    # transaction, so nothing is re-capitalised, re-dated or re-worked out
    local_cur.execute("SET LOCAL session_replication_role = 'replica';")

    columns, local, online = {}, {}, {}
    for table, key in TABLES:
        here, there = column_names(local_cur, table), column_names(online_cur, table)
        if not there or here != there:
            raise StopSync(f"The columns of {table} differ. "
                           f"Only local: {sorted(set(here) - set(there))}. "
                           f"Only Supabase: {sorted(set(there) - set(here))}.")
        columns[table] = there
        local[table] = read_rows(local_cur, table, key, there)
        online[table] = read_rows(online_cur, table, key, there)

    add_missing_dates(local_cur, online_cur)

    # Titles from both sides, so removed rows still have a name in the report
    titles = {t: {**local[t], **online[t]} for t, _ in TABLES if t not in TITLE_ID}
    diffs = {t: compare(local[t], online[t]) for t, _ in TABLES}
    for table, _ in TABLES:
        report(table, local[table], online[table], diffs[table], titles)

    # --- safety checks, before anything is written
    binned = read_recycle_bin(online_cur)
    problems = []
    for table, _ in TABLES:
        if local[table] and not online[table]:
            raise StopSync(f"Supabase returned nothing for {table}.")
        lost = only_on_this_laptop(table, local[table], online[table], binned)
        if lost:
            problems.append(f"{table}: {len(lost)} row(s) exist only on this laptop:")
            problems += [f"    {describe(table, local[table][i], titles)}"
                         for i in sorted(lost)[:LINES_SHOWN]]
        removals = len(diffs[table][2])
        limit = max(MAX_REMOVALS, int(len(local[table]) * MAX_REMOVAL_SHARE))
        if removals > limit:
            problems.append(f"{table}: {removals} removals is more than the limit of {limit}.")
    if problems:
        for line in problems:
            print("WARNING " + line)
        if not allow_removals:
            raise StopSync("Check the warnings above. If those removals are right, "
                           "run again with --allow-removals.")

    # --- write. Old versions are cleared from every table first, so a new row
    # can never clash with an old one (same code or TMDB id under a new ID)
    for table, key in TABLES:
        added, changed, removed = diffs[table]
        gone = list(removed)
        if table not in TITLE_ID:  # an id that now belongs to a different title
            gone += [i for i in changed if local[table][i]["tmdb_id"] != online[table][i]["tmdb_id"]]
        save_to_local_bin(local_cur, table, key, gone)
        if changed or removed:
            local_cur.execute(f"DELETE FROM {table} WHERE {key} = ANY(%s);", (changed + removed,))

    for table, _ in TABLES:
        added, changed, _ = diffs[table]
        names = columns[table]
        marks = ", ".join(["%s"] * len(names))
        for i in added + changed:
            local_cur.execute(
                f"INSERT INTO {table} ({', '.join(names)}) VALUES ({marks});",
                [online[table][i][c] for c in names])

    # --- proof: read local again, it must be identical to Supabase
    for table, key in TABLES:
        if read_rows(local_cur, table, key, columns[table]) != online[table]:
            raise StopSync(f"{table} is still different after copying.")


def main():
    options = set(sys.argv[1:])
    unknown = options - {"--preview", "--check", "--allow-removals"}
    if unknown:  # a mistyped option must never start a real sync
        print(f"Unknown option: {', '.join(sorted(unknown))}. "
              "Use --preview or --allow-removals.")
        sys.exit(1)
    preview = bool(options & {"--preview", "--check"})

    try:
        local_conn = psycopg2.connect(**LOCAL_PARAMS)
    except Exception as e:
        print(f"Could not connect to cinepipe: {e}")
        sys.exit(1)

    try:
        supabase_conn = psycopg2.connect(**SUPABASE_PARAMS)
        # Read-only, and every table is read as it was at the same moment
        supabase_conn.set_session(isolation_level="REPEATABLE READ", readonly=True)
    except Exception as e:
        print(f"Could not connect to Supabase: {e}")
        local_conn.close()
        sys.exit(1)

    local_cur = local_conn.cursor()
    try:
        sync(local_cur, supabase_conn.cursor(), "--allow-removals" in options)
        if preview:
            local_conn.rollback()
            print("PREVIEW ONLY. Nothing was changed. The real run passed its checks.")
        else:
            local_conn.commit()
            # counters are not undone by a rollback, so they move only now
            for table, key in TABLES:
                move_counter_forward(local_cur, table, key)
            local_conn.commit()
            print("SYNC COMPLETE. Local matches Supabase.")
    except Exception as e:
        local_conn.rollback()
        print(f"SYNC STOPPED. Nothing was changed. {e}")
        sys.exit(1)
    finally:
        local_conn.close()
        supabase_conn.close()


if __name__ == "__main__":
    main()
