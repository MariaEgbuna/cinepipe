# Deployment and Setup Guide

This guide walks you through setting up the database from scratch. For what every table, trigger, procedure and view does, see the [full documentation](database-documentation.md).

**What you will do**

1. Create an empty database.
2. Run the four SQL files, in order.
3. Fill the calendar.
4. Check that everything works with four short tests.
5. Optional: load the sample data.

---

## Prerequisites

Before you start, make sure you have the following:

- **PostgreSQL 17** installed and running locally
- An empty database, for example `cinepipe` (`CREATE DATABASE cinepipe;`)
- A PostgreSQL client to run the SQL files: psql, DBeaver, or similar

Don't create **ANY** schemas by hand. The first SQL file creates `registry`, `watchlogs` and `archive` itself, and it will fail if they already exist.

---

## 1. Database Setup

Run the SQL files in this exact order. Each file depends on the one before it, so running them out of order will cause errors.

1. `1-tables.sql`: Creates the three schemas, the calendar table, the catalogue and log tables, constraints, foreign keys, indexes (including the GIN indexes for genres) and the recycle bin tables.
2. `2-procedures.sql`: Installs the stored procedures for titles and the calendar.
3. `3-triggers.sql`: Installs the trigger functions and attaches the triggers (cleaning, checks, status automation, audit logging, timestamps).
4. `4-views.sql`: Creates the views for lists, statistics and rating changes. `v_season_rating_changes` has to exist before `v_series_rating_changes`, and the file already runs them in that order.

From the project folder, you can run these with `psql`:

```bash
psql -U your_user -d cinepipe -f sql/1-tables.sql
psql -U your_user -d cinepipe -f sql/2-procedures.sql
psql -U your_user -d cinepipe -f sql/3-triggers.sql
psql -U your_user -d cinepipe -f sql/4-views.sql
```

In DBeaver or another client, open each file and run it as a script, in the same order.

---

## 2. Fill the Calendar

Every log points to a date in `public.dates_table`, and the table starts empty. A log can only use a date that exists in it. Add the first day, then extend the calendar to the end of the current year:

```sql
INSERT INTO public.dates_table (date_key) VALUES ('2025-01-01')
ON CONFLICT (date_key) DO NOTHING;

CALL public.extend_calendar(EXTRACT(YEAR FROM CURRENT_DATE)::INT);
```

A trigger fills in the year, month, weekday and weekend columns for you, so the date is all you need to give. `extend_calendar` adds every day after the last one in the table, up to 31 December of the year you give it. Run it again at the start of each new year, with the new year as the number. The year must be 2025 or later.

---

## 3. Verifying the Setup

These four tests confirm that the core automation works. They create one test show and then delete it again. Run them on a fresh database, **before** loading the sample data. Test 4 deletes the test show and its logs.

**Test 1: Code generation**

```sql
CALL registry.add_metadata('Series', 'Test Show', 2020, 'US', 'FOX', 22,
                           ARRAY['Comedy'], 999999, 'Returning', NULL, 2, 20, 0);

SELECT series_code, title, platform, log_status
FROM registry.series_metadata WHERE tmdb_id = 999999;
```

You should see the code `TES-20` (the first three letters of the title plus the last two digits of the year), and the platform in capitals. `log_status` is `Backlog` because nothing has been logged yet. The code is made by the `fn_process_metadata` trigger, with no manual input.

**Test 2: Status automation**

```sql
INSERT INTO watchlogs.series_log
    (series_id, season_no, total_episodes, episodes_watched, rating, review, start_date)
SELECT series_id, 1, 10, 10, 8.0, 'Test', CURRENT_DATE
FROM registry.series_metadata WHERE series_code = 'TES-20';

SELECT watch_status, end_date, score_verdict, is_rewatch FROM watchlogs.series_log;

SELECT log_status FROM registry.series_metadata WHERE series_code = 'TES-20';
```

The row starts as `Ongoing` (the default), but all 10 of 10 episodes are watched. The `fn_process_log_entry` trigger should have changed the status to `Finished`, set the end date to today, and turned the 8.0 rating into the verdict `Good`. The second query should now show `Logged`.

**Test 3: Rewatch detection**

```sql
INSERT INTO watchlogs.series_log
    (series_id, season_no, total_episodes, episodes_watched, rating, review, start_date)
SELECT series_id, 1, 10, 10, 9.0, 'Test', CURRENT_DATE - 1
FROM registry.series_metadata WHERE series_code = 'TES-20';

SELECT log_id, start_date, rating, is_rewatch FROM watchlogs.series_log ORDER BY log_id;
```

This adds a second log of the same season. The trigger notices a Finished log of the same season already exists, so the new row has `is_rewatch` set to true even though nobody set it. The rating views pick it up too:

```sql
SELECT * FROM watchlogs.v_season_rating_changes;
```

You should get one row: rewatch 1, old watch `First Watch`, old rating 8.0, new rating 9.0, change 1.0, verdict `Went Up`.

**Test 4: Audit logging, and cleaning up**

```sql
DELETE FROM watchlogs.series_log
WHERE series_id = (SELECT series_id FROM registry.series_metadata WHERE series_code = 'TES-20');
CALL registry.remove_metadata('Series', 'TES-20');

SELECT content_type, row_data->>'rating' AS rating FROM archive.log_audit;
SELECT content_type, original_data->>'series_code' AS code FROM archive.metadata_audit;
```

Both queries should return rows. They show the deleted logs and the deleted show, saved as JSONB snapshots by the `fn_audit_deletions` trigger. Logs are removed before the show, because a show that still has logs cannot be deleted. To bring the test show back, see the recovery steps in the [System Audit](system-audit.md).

If all four tests gave the results above, the setup is working.

---

## 4. Optional: Load the Sample Data

`5-sample-data.sql` adds a small library to play with: 5 series, 7 movies and their watch logs, including rewatches, a dropped season, a dropped movie and titles still in the backlog. Titles go in through `add_metadata`, and watches straight into the log tables, where the triggers fill in the rest.

```bash
psql -U your_user -d cinepipe -f sql/5-sample-data.sql
```

Use it on an empty database only. If any series or movie already exists, the script stops and undoes itself, so it cannot touch real data. The checks at the bottom of the file show what each part should look like.

---

## 5. Using the System

Once the SQL files are loaded and verified, the database is ready. Titles are added and watches are logged in the [app](https://github.com/MariaEgbuna/cinepipe-app).

Treat Supabase as the source of truth: add, log and delete there only, and use the local database as a backup (see [the sync script](database-documentation.md#8-the-sync-script)).
