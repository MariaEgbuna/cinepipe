# CinePipe

This is the database behind CinePipe. **[Open the app](https://cinepipe-app.vercel.app/)** · **[App code](https://github.com/MariaEgbuna/cinepipe-app)**

I used to track what I watched using spreadsheets. While I was learning SQL (specifically psql), I built a database instead: it logs what I watch, when I start and finish it, and other details about each movie or show. Then I added Python and the TMDB API to fetch those details, and finally an app to log from.

Want the full detail? The [complete documentation](docs/database-documentation.md) covers every table, trigger, procedure and view.

* * *

## What It Can Tell Me

The logs are only useful if I can ask them things. My favourite question is how my opinion changed when I rewatched something. This is Season 1 of Bob's Burgers. I watched it before I started logging, so the first row has nothing to compare against. The second row compares itself with the first.

| series_code | season_no | rewatch | old_watch | old_rating | new_rating | change | verdict |
|---|---|---|---|---|---|---|---|
| BOB-11 | 1 | Rewatch 1 | Not Logged | | 8.0 | | No Rating To Compare |
| BOB-11 | 1 | Rewatch 2 | Rewatch 1 | 8.0 | 9.5 | 1.5 | Went Up |

The views also show what I'm in the middle of watching, where each series and movie stands, and my binge habits.

* * *

## How The Pieces Connect

```
TMDB → Python scripts → local database ── titles ──→ Supabase ←── app
                              ↑                          │
                              └───────── watches ────────┘
```

The database lives in two places: a local copy and an online one on Supabase. Titles start locally and are copied up. Watches are logged in the app, so they start on Supabase, and `py/sync_supabase.py` copies them down to the local copy, which is their backup. The backups and the schedule around it are specific to my machine, so they aren't in this repo.

* * *

## How It's Wired

![CinePipe ER Diagram](images/cinepipe-erd.png)

| Table | What it stores |
|---|---|
| `dates_table` | A pre-generated calendar. Every watch log points to a date in here, so date-based reports need no messy joins. |
| `series_metadata` | One row per show: title, TMDB ID, genres, total episodes, and so on. |
| `movie_metadata` | One row per film: title, TMDB ID, genres, runtime, and so on. |
| `series_log` | One row per season I watch. A rewatch gets its own row. |
| `movie_log` | One row per movie watch. |
| `metadata_audit`, `log_audit` | A copy of every deleted row, saved as JSONB. My recycle bin. |
| `sync_state` | How far each sync has got. Only `py/sync_supabase.py` uses it. |

* * *

## How It Works

**Writing data.** I decided early on that I wouldn't write directly to any table by hand. Titles are added through stored procedures: `add_metadata` registers a new show or movie. Watches are logged from the app, through [its own database functions](https://github.com/MariaEgbuna/cinepipe-app/blob/main/sql/app-logging.sql). The triggers apply the same rules either way. Without the app, use `series_watch` and `movie_watch`.

**Triggers.** Trigger functions run in the background whenever data changes. They tidy titles and genres, build a short code for each title (like `BOB-11` for Bob's Burgers, 2011), flag rewatches, work out whether a season is finished, turn a rating into a verdict like Good or Excellent, and copy every deleted row into the recycle bin.

**Python.** The scripts in `py/` talk to the TMDB API, except `sync_supabase.py`, which only moves data between my two databases. They read the database login from the standard PostgreSQL environment variables (`PGDATABASE`, `PGUSER`, `PGPASSWORD`, `PGHOST`, `PGPORT`) and the TMDB key from `TMDB_API_KEY`, so nothing private is in the code.

* * *

## Project Structure

```
cinepipe/
├── sql/
│   ├── 1-tables.sql
│   ├── 2-procedures.sql
│   ├── 3-triggers.sql
│   ├── 4-views.sql
│   ├── 5-sample-data.sql
│   └── cheat-sheet.sql      -- Handy queries to copy from
├── py/
│   ├── add_metadata.py      -- Looks up a title on TMDB and registers it
│   ├── update_series.py     -- Refreshes one series from TMDB
│   ├── update_all.py        -- Refreshes every series from TMDB
│   ├── backfill-poster.py   -- Fills in missing posters from TMDB
│   ├── backfill-synopsis.py -- Fills in missing synopses from TMDB
│   └── sync_supabase.py     -- Syncs with Supabase: watches down, titles up
├── docs/
├── images/
└── README.md
```

To set it up, run files 1 to 4 in order, because each one depends on the one before it. File 5 is optional: a small sample library for an empty database. `cheat-sheet.sql` is not part of the setup, so don't run it from top to bottom. The [setup guide](docs/getting-started.md) has the details.

* * *

## Docs

| Document | What it covers |
|---|---|
| [Database Documentation](docs/database-documentation.md) | The full reference: tables, triggers, procedures, views and known quirks |
| [Setup Guide](docs/getting-started.md) | Prerequisites, SQL execution order, and verification steps |
| [System Audit](docs/system-audit.md) | The recycle bin, data recovery, and trigger health checks |
| [View Architecture & Indexing](docs/view-indexing.md) | The views and the genre index |

* * *

## Tech Stack

- **Database:** PostgreSQL 17, with a Supabase mirror
- **Database Language:** SQL / PL/pgSQL
- **Scripting:** Python 3
- **External API:** TMDB API
- **Tooling:** DBeaver, VS Code

* * *

<sub>This product uses the TMDB API but is not endorsed or certified by TMDB.</sub>
