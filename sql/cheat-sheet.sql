-- CINEPIPE - SQL CHEAT SHEET

SELECT * FROM public.dates_table AS dt;
SELECT * FROM registry.movie_metadata AS mm;
SELECT * FROM registry.series_metadata AS sm;
SELECT * FROM watchlogs.movie_log AS ml;
SELECT * FROM watchlogs.series_log AS sl;

-- ============================================================
-- ADD METADATA
-- ============================================================
-- Normally done in the app. On your own setup, run these on Supabase only.

-- Add a Movie
CALL registry.add_metadata(
    p_type       => 'Movie',
    p_title      => '[Title]',
    p_year       => [YYYY],
    p_country    => '[XX]',         -- 2-letter country code e.g. 'US', 'NG', 'JP'
    p_extra_info => '[Director]',
    p_runtime    => [mins],
    p_genres     => ARRAY['[Genre1]', '[Genre2]'],
    p_tmdb_id    => [ID]
);

-- Add a Series
CALL registry.add_metadata(
    p_type        => 'Series',
    p_title       => '[Title]',
    p_year        => [YYYY],
    p_country     => '[XX]',
    p_extra_info  => '[Platform]',  -- e.g. 'NETFLIX', 'HBO', 'PRIME'
    p_runtime     => [mins],        -- avg episode runtime
    p_genres      => ARRAY['[Genre1]', '[Genre2]'],
    p_tmdb_id     => [ID],
    p_status      => '[Status]',    -- 'Returning', 'Ended', 'Cancelled', 'TBD'
    p_completed   => [YYYY],        -- year ended, NULL if still running
    p_seasons     => [N],
    p_episodes    => [N],
    p_seasons_pre_log => [N]        -- seasons watched before you started logging, default 0
);


-- LOG A WATCH
-- ============================================================

-- NOTE: Supabase is the source of truth. Run anything that adds, logs or
-- deletes there, never on the local backup: the next sync would undo it or
-- stop. Watches are normally logged in the app.

-- Log a Movie (Ongoing)
CALL watchlogs.movie_watch(
    p_movie_code  => '[XXX-YY]',
    p_watch_status => 'Ongoing',
    p_device      => 'Laptop',      -- 'Laptop', 'Phone', 'Both'
    p_start_date  => '[YYYY-MM-DD]'
);

-- Log a Movie (Finished)
CALL watchlogs.movie_watch(
    p_movie_code  => '[XXX-YY]',
    p_rating      => [0.0-10.0],
    p_review      => '[Review text]',
    p_watch_status => 'Finished',
    p_device      => 'Laptop',
    p_start_date  => '[YYYY-MM-DD]',
    p_end_date    => '[YYYY-MM-DD]'
);

-- Log a Movie (Dropped)
CALL watchlogs.movie_watch(
    p_movie_code  => '[XXX-YY]',
    p_watch_status => 'Dropped',
    p_device      => 'Laptop',
    p_start_date  => '[YYYY-MM-DD]'
);

-- Log a Movie (Rewatch)
CALL watchlogs.movie_watch(
    p_movie_code  => '[XXX-YY]',
    p_rating      => [0.0-10.0],
    p_review      => '[Review text]',
    p_watch_status => 'Finished',
    p_is_rewatch  => TRUE,
    p_device      => 'Laptop',
    p_start_date  => '[YYYY-MM-DD]',
    p_end_date    => '[YYYY-MM-DD]'
);

-- --------------------------------------

-- Log a Series Season (Ongoing)
CALL watchlogs.series_watch(
    p_series_code      => '[XXX-YY]',
    p_season_no        => [N],
    p_total_episodes   => [N],
    p_episodes_watched => [N],
    p_watch_type       => 'Casual',  -- 'Background', 'Binge', 'Casual', 'Batch', 'Daily', 'Live'
    p_rating           => NULL,
    p_device           => 'Laptop',
    p_watch_status     => 'Ongoing',
    p_start_date       => '[YYYY-MM-DD]'
);

-- Log a Series Season (Finished)
CALL watchlogs.series_watch(
    p_series_code      => '[XXX-YY]',
    p_season_no        => [N],
    p_total_episodes   => [N],
    p_episodes_watched => [N],
    p_watch_type       => 'Casual',
    p_rating           => [0.0-10.0],
    p_review           => '[Review text]',
    p_device           => 'Laptop',
    p_watch_status     => 'Finished',
    p_start_date       => '[YYYY-MM-DD]',
    p_end_date         => '[YYYY-MM-DD]'
);

-- Log a Series Season (Dropped)
CALL watchlogs.series_watch(
    p_series_code      => '[XXX-YY]',
    p_season_no        => [N],
    p_total_episodes   => [N],
    p_episodes_watched => [N],
    p_watch_type       => 'Casual',
    p_rating           => NULL,
    p_device           => 'Laptop',
    p_watch_status     => 'Dropped',
    p_start_date       => '[YYYY-MM-DD]'
);

-- Log a Series Season (On-Hold)
CALL watchlogs.series_watch(
    p_series_code      => '[XXX-YY]',
    p_season_no        => [N],
    p_total_episodes   => [N],
    p_episodes_watched => [N],
    p_watch_type       => 'Casual',
    p_rating           => NULL,
    p_device           => 'Laptop',
    p_watch_status     => 'On-Hold',
    p_start_date       => '[YYYY-MM-DD]'
);


-- DELETE RECORDS
-- ============================================================

-- Remove a Movie from Metadata
CALL registry.remove_metadata('Movie', '[XXX-YY]');

-- Remove a Series from Metadata
CALL registry.remove_metadata('Series', '[XXX-YY]');

-- Remove a Log Entry
CALL watchlogs.remove_log('Movie', [log_id]);
CALL watchlogs.remove_log('Series', [log_id]);


-- VIEWS (Read-Only Queries)
-- ============================================================

-- Currently watching
SELECT * FROM watchlogs.v_series_watchlist;    -- seasons in progress, with % complete
SELECT * FROM watchlogs.v_movie_watchlist;     -- movies marked Ongoing

-- Watch status and progress
SELECT * FROM registry.v_movie_status;
SELECT * FROM registry.v_movie_status WHERE watch_status = 'Pending';       -- movies with no logs yet
SELECT * FROM registry.v_series_status;
SELECT * FROM registry.v_series_status WHERE watch_status = 'Not Started';  -- also: Watching, Rewatching, Caught Up, Finished, Dropped, Pending

-- Rating changes after rewatches (one row per rewatch, biggest jumps first)
SELECT * FROM watchlogs.v_rewatch_rating_changes ORDER BY change DESC NULLS LAST;          -- movies
SELECT * FROM watchlogs.v_rewatch_rating_changes WHERE movie_code = '[XXX-YY]';            -- one movie
SELECT * FROM watchlogs.v_rewatch_rating_changes WHERE verdict = 'Went Down';              -- also: Went Up, No Change, No Earlier Log
SELECT * FROM watchlogs.v_season_rating_changes ORDER BY change DESC NULLS LAST;           -- series seasons
SELECT * FROM watchlogs.v_season_rating_changes WHERE series_code = 'BOB-11';            -- one series

-- Rating changes per series (first to last rating per season, averaged)
SELECT * FROM watchlogs.v_series_rating_changes ORDER BY change DESC;

-- Genre ratings (first watches only)
SELECT * FROM watchlogs.v_genre_ratings;
SELECT * FROM watchlogs.v_genre_ratings WHERE media_type = 'Movie';
SELECT * FROM watchlogs.v_genre_ratings WHERE media_type = 'Series';

-- Stats and patterns
SELECT * FROM watchlogs.v_most_rewatched_movies;        -- ranked by rewatch count
SELECT * FROM watchlogs.v_legacy_lifetime_wrapped;      -- lifetime totals, movies vs series
SELECT * FROM watchlogs.v_binge_patterns;               -- which days you start binges
SELECT * FROM watchlogs.v_monthly_movies ORDER BY year DESC, month_num DESC;    -- latest month first
SELECT * FROM watchlogs.v_monthly_series ORDER BY year DESC, month_num DESC;

-- Admin toolbox (recovery & maintenance syntax)
SELECT * FROM registry.v_admin_toolbox;
SELECT * FROM registry.v_admin_toolbox WHERE category = 'Recovery';
SELECT * FROM registry.v_admin_toolbox WHERE category = 'Maintenance';
SELECT * FROM registry.v_admin_toolbox WHERE category = 'Audit';


-- MAINTENANCE
-- ============================================================

-- Extend the calendar
CALL public.extend_calendar([YYYY]);

-- Reset sequences after a bulk import
SELECT setval(pg_get_serial_sequence('registry.movie_metadata', 'movie_id'), (SELECT MAX(movie_id) FROM registry.movie_metadata));
SELECT setval(pg_get_serial_sequence('registry.series_metadata', 'series_id'), (SELECT MAX(series_id) FROM registry.series_metadata));
SELECT setval(pg_get_serial_sequence('watchlogs.series_log', 'log_id'), (SELECT MAX(log_id) FROM watchlogs.series_log));
SELECT setval(pg_get_serial_sequence('watchlogs.movie_log', 'log_id'), (SELECT MAX(log_id) FROM watchlogs.movie_log));

-- Empty recycle bin (audit tables)
TRUNCATE TABLE archive.log_audit, archive.metadata_audit;