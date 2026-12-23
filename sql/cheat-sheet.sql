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


-- Watches are logged, edited and deleted in the app.


-- DELETE RECORDS
-- ============================================================

-- Remove a Movie from Metadata
CALL registry.remove_metadata('Movie', '[XXX-YY]');

-- Remove a Series from Metadata
CALL registry.remove_metadata('Series', '[XXX-YY]');


-- ============================================================
-- VIEWS (Read-Only Queries)
-- ============================================================

-- Currently watching
SELECT * FROM watchlogs.v_series_watchlist;    -- seasons in progress, with % complete
SELECT * FROM watchlogs.v_movie_watchlist;     -- movies marked Ongoing

-- Watch status and progress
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
SELECT * FROM watchlogs.v_legacy_lifetime_wrapped;      -- lifetime totals, movies vs series
SELECT * FROM watchlogs.v_binge_patterns;               -- which days you start binges

-- ============================================================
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