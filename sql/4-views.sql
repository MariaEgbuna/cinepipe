-- ╔══════════════════════════════════════════════════════════════╗
-- ║  watchlogs.v_genre_ratings                                   ║
-- ║  Average rating for each genre, with movies and series kept  ║
-- ║  apart                                                       ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    movie_log, movie_metadata, series_log,        ║
-- ║                series_metadata                               ║
-- ║  ONE ROW PER   media type and genre                          ║
-- ║  SHOWS         number rated, average, lowest and highest     ║
-- ║                rating                                        ║
-- ║  NOTE          First watches only, rewatches are left out.   ║
-- ║                One exception: a movie with watched_pre_log   ║
-- ║                set still counts its first logged watch.      ║
-- ║                Each rated season of a series counts as one   ║
-- ║                rating.                                       ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE VIEW watchlogs.v_genre_ratings AS
WITH combined AS (
    SELECT
        UNNEST(mm.genres) AS genre,
        ml.rating,
        'Movie'::TEXT AS media_type
    FROM watchlogs.movie_log ml
    INNER JOIN registry.movie_metadata mm ON ml.movie_id = mm.movie_id
    WHERE ml.rating IS NOT NULL
        AND (
            ml.is_rewatch = FALSE
            -- A movie watched before logging started: its first logged watch still counts
            OR (mm.watched_pre_log
                AND ml.log_id = (
                    SELECT MIN(f.log_id) FROM watchlogs.movie_log f WHERE f.movie_id = ml.movie_id
                ))
        )
    UNION ALL
    SELECT
        UNNEST(sm.genres) AS genre,
        sl.rating,
        'Series'::TEXT AS media_type
    FROM watchlogs.series_log sl
    INNER JOIN registry.series_metadata sm ON sl.series_id = sm.series_id
    WHERE sl.rating IS NOT NULL
        AND sl.is_rewatch = FALSE
)
SELECT
    media_type,
    genre,
    COUNT(*) AS total_rated,
    ROUND(AVG(rating)::NUMERIC, 2) AS avg_rating,
    MIN(rating) AS lowest,
    MAX(rating) AS highest
FROM combined
GROUP BY media_type, genre
ORDER BY media_type, avg_rating DESC;

COMMENT ON VIEW watchlogs.v_genre_ratings IS 'Average rating for each genre, with movies and series kept apart';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  watchlogs.v_binge_patterns                                  ║
-- ║  Which days of the week I start my binges                    ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    series_log, series_metadata, dates_table      ║
-- ║  ONE ROW PER   day of the week                               ║
-- ║  SHOWS         binge count, average length, average season   ║
-- ║                size, hours per session, share of all binges  ║
-- ║  NOTE          Only seasons logged with the Binge watch type ║
-- ║                are counted.                                  ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE VIEW watchlogs.v_binge_patterns AS
WITH session_metrics AS (
    SELECT 
        dt.day_short,
        dt.day_of_week_index,
        sm.avg_runtime,
        sl.total_episodes,
        GREATEST(COALESCE(sl.end_date, sl.start_date) - sl.start_date + 1, 1) AS span_days
    FROM watchlogs.series_log AS sl
    INNER JOIN public.dates_table AS dt ON sl.start_date = dt.date_key
    INNER JOIN registry.series_metadata AS sm ON sl.series_id = sm.series_id
    WHERE sl.watch_type = 'Binge'
)
SELECT 
    day_short,
    COUNT(*) AS binge_count,
    ROUND(AVG(span_days)::NUMERIC, 2) AS avg_binge_span,
    ROUND(AVG(avg_runtime)::NUMERIC, 2) AS avg_ep_length,
    ROUND(AVG(total_episodes)::NUMERIC, 2) AS avg_season_size,
    ROUND((AVG(avg_runtime) * AVG(total_episodes)) / 60.0, 1) AS avg_hours_per_session,
    ROUND((COUNT(*)::NUMERIC * 100.0) / SUM(COUNT(*)) OVER (), 1) AS share_pct
FROM session_metrics
GROUP BY day_short, day_of_week_index
ORDER BY day_of_week_index;

COMMENT ON VIEW watchlogs.v_binge_patterns IS 'Which days of the week you start your binges';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  watchlogs.v_series_watchlist                                ║
-- ║  Seasons you are in the middle of right now                  ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    series_log, series_metadata                   ║
-- ║  ONE ROW PER   season that is Ongoing or On-Hold (its latest ║
-- ║                log)                                          ║
-- ║  SHOWS         episodes watched, season size, percent        ║
-- ║                complete, device, poster path, synopsis       ║
-- ║  NOTE          Sorted by percent complete, highest first.    ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE VIEW watchlogs.v_series_watchlist AS
WITH ranked_logs AS (
    SELECT 
        sl.log_id,
        sl.series_id,
        sl.season_no,
        sl.episodes_watched,
        sl.total_episodes,
        sl.watch_status,
        sl.device, 
        ROW_NUMBER() OVER (
            PARTITION BY sl.series_id, sl.season_no 
            ORDER BY sl.log_id DESC
        ) AS rn
    FROM watchlogs.series_log sl
    WHERE sl.watch_status IN ('Ongoing', 'On-Hold')
)
SELECT 
    rl.log_id,
    sm.series_id,             
    sm.series_code,          
    sm.title,
    rl.season_no,
    rl.episodes_watched,
    rl.total_episodes AS season_episodes,
    rl.device, 
    ROUND( ( (rl.episodes_watched::NUMERIC / NULLIF(rl.total_episodes, 0)::NUMERIC) * 100), 1 ) AS season_percent_complete,
    sm.poster_path,
    sm.synopsis
FROM registry.series_metadata sm
JOIN ranked_logs rl ON sm.series_id = rl.series_id
WHERE rl.rn = 1
ORDER BY season_percent_complete DESC, sm.title ASC;

COMMENT ON VIEW watchlogs.v_series_watchlist IS 'Seasons you are in the middle of right now';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  watchlogs.v_movie_watchlist                                 ║
-- ║  Movies you are watching right now                           ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    movie_log, movie_metadata                     ║
-- ║  ONE ROW PER   movie log marked Ongoing                      ║
-- ║  SHOWS         title, dates, rating, rewatch flag, watch     ║
-- ║                status, device, poster path, synopsis         ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE VIEW watchlogs.v_movie_watchlist AS
SELECT
    ml.log_id,
    ml.movie_id,
    mm.title,
    ml.start_date,
    ml.end_date,
    ml.rating,
    ml.is_rewatch,
    ml.watch_status,
    ml.device,
    mm.poster_path,
    mm.synopsis
FROM watchlogs.movie_log AS ml
INNER JOIN registry.movie_metadata AS mm ON ml.movie_id = mm.movie_id
WHERE ml.watch_status = 'Ongoing';

COMMENT ON VIEW watchlogs.v_movie_watchlist IS 'Movies you are watching right now';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.v_movie_status                                     ║
-- ║  Where every movie stands in your watch progress             ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    movie_metadata, movie_log                     ║
-- ║  ONE ROW PER   movie                                         ║
-- ║  SHOWS         runtime, log status, watch status, poster path║
-- ║                synopsis                                      ║
-- ║  NOTE          Movies with no logs show Pending. With several║
-- ║                logs, the status shown is the one that sorts  ║
-- ║                last alphabetically, not the newest.          ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE VIEW registry.v_movie_status AS
SELECT 
    mm.movie_id,
    movie_code,
    title,
    runtime_mins,
    log_status,
    COALESCE(MAX(ml.watch_status), 'Pending') AS watch_status,
    mm.poster_path,
    mm.synopsis
FROM registry.movie_metadata mm
LEFT JOIN watchlogs.movie_log ml ON mm.movie_id = ml.movie_id
GROUP BY mm.movie_id, movie_code, title, runtime_mins, log_status, mm.poster_path, mm.synopsis
ORDER BY mm.title;

COMMENT ON VIEW registry.v_movie_status IS 'Where every movie stands in your watch progress';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.v_series_status                                    ║
-- ║  Where every series stands, from Not Started to Finished     ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    series_metadata, series_log                   ║
-- ║  ONE ROW PER   series                                        ║
-- ║  SHOWS         progress like 3 / 5, and a status: Watching,  ║
-- ║                Rewatching, Caught Up, Finished, Dropped,     ║
-- ║                Pending or Not Started. Also poster path and  ║
-- ║                synopsis.                                     ║
-- ║  NOTE          Seasons you watched before you started logging║
-- ║                count toward progress.                        ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE VIEW registry.v_series_status AS
WITH series_agg AS (
    SELECT
        sm.series_id,
        sm.series_code,
        sm.title,
        sm.total_seasons,
        sm.platform,
        sm.status,
        sm.poster_path,
        sm.synopsis,
        -- Calculate total seasons finished (Legacy + Logged)
        GREATEST(
            sm.seasons_pre_log::INTEGER,
            COALESCE(MAX(sl.season_no) FILTER (WHERE sl.watch_status = 'Finished'), 0)
        ) AS seasons_completed,
        -- Detect status flags
        BOOL_OR(sl.watch_status = 'Ongoing' AND sl.is_rewatch = FALSE) AS is_actively_watching,
        BOOL_OR(sl.watch_status = 'Ongoing' AND sl.is_rewatch = TRUE) AS is_currently_rewatching,
        BOOL_OR(sl.watch_status = 'Dropped') AS dropped
    FROM registry.series_metadata sm
    LEFT JOIN watchlogs.series_log sl ON sm.series_id = sl.series_id
    GROUP BY sm.series_id, sm.series_code, sm.title, sm.total_seasons, sm.seasons_pre_log, sm.platform, sm.poster_path, sm.synopsis
)
SELECT
    series_id,
    series_code,
    title,
    platform,
    seasons_completed || ' / ' || total_seasons AS progress,
    CASE
        WHEN is_actively_watching THEN 'Watching'
        WHEN is_currently_rewatching THEN 'Rewatching'
        WHEN seasons_completed >= total_seasons AND total_seasons > 0 AND status = 'Returning' THEN 'Caught Up'
        WHEN seasons_completed >= total_seasons AND total_seasons > 0 THEN 'Finished'
        WHEN dropped THEN 'Dropped'
        WHEN seasons_completed > 0 AND seasons_completed < total_seasons THEN 'Pending'
        ELSE 'Not Started'
    END AS watch_status,
    poster_path,
    synopsis
FROM series_agg
ORDER BY title;

COMMENT ON VIEW registry.v_series_status IS 'Where every series stands, from Not Started to Finished';

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.v_admin_toolbox                                    ║
-- ║  A menu of ready-to-copy admin queries                       ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  READS FROM    nothing, it is a fixed list                   ║
-- ║  ONE ROW PER   tool                                          ║
-- ║  SHOWS         category (Recovery, Maintenance or Audit),    ║
-- ║                tool name and the query to run                ║
-- ║  NOTE          Replace [ID], [LOG_ID] and [YEAR] with real   ║
-- ║                values before running a query.                ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE VIEW registry.v_admin_toolbox AS
SELECT
    'Recovery'::TEXT AS category,
    'Series Metadata Restore'::TEXT AS tool,
    'INSERT INTO registry.series_metadata SELECT * FROM jsonb_populate_record(NULL::registry.series_metadata, (SELECT original_data || jsonb_build_object(''latest_log_id'', NULL) FROM archive.metadata_audit WHERE entity_id = [ID] AND content_type = ''series'' LIMIT 1));'::TEXT AS query
UNION ALL
SELECT
    'Recovery',
    'Movie Metadata Restore',
    'INSERT INTO registry.movie_metadata SELECT * FROM jsonb_populate_record(NULL::registry.movie_metadata, (SELECT jsonb_build_object(''watched_pre_log'', FALSE) || original_data || jsonb_build_object(''latest_log_id'', NULL) FROM archive.metadata_audit WHERE entity_id = [ID] AND content_type = ''movie'' LIMIT 1));'
UNION ALL
SELECT
    'Recovery',
    'Series Log Restore',
    'INSERT INTO watchlogs.series_log SELECT * FROM jsonb_populate_record(NULL::watchlogs.series_log, (SELECT row_data FROM archive.log_audit WHERE log_id = [LOG_ID] LIMIT 1));'
UNION ALL
SELECT
    'Recovery',
    'Movie Log Restore',
    'INSERT INTO watchlogs.movie_log SELECT * FROM jsonb_populate_record(NULL::watchlogs.movie_log, (SELECT row_data FROM archive.log_audit WHERE log_id = [LOG_ID] LIMIT 1));'
UNION ALL
SELECT
    'Maintenance',
    'Empty Recycle Bin',
    'TRUNCATE TABLE archive.log_audit, archive.metadata_audit;'
UNION ALL
SELECT
    'Maintenance',
    'Extend Calendar Table',
    'CALL public.extend_calendar([YEAR]);'
UNION ALL
SELECT
    'Audit',
    'Drop Procedure Tool',
    'SELECT proname, ''DROP PROCEDURE '' || oid::regprocedure || '';'' AS drop_procedure FROM pg_proc WHERE proname IN (''series_watch'', ''movie_watch'', ''add_metadata'', ''extend_calendar'', ''remove_metadata'', ''remove_log'');'
UNION ALL
SELECT
    'Audit',
    'List Functions and Triggers',
    'SELECT n.nspname AS schema, p.proname AS function_name, t.event_object_table AS table_name, t.trigger_name, string_agg(t.event_manipulation, '', '' ORDER BY t.event_manipulation) AS trigger_events, CASE WHEN t.trigger_name IS NULL THEN ''utility'' ELSE ''trigger function'' END AS function_type FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace LEFT JOIN information_schema.triggers t ON t.action_statement ILIKE ''%'' || p.proname || ''%'' WHERE n.nspname IN (''registry'', ''watchlogs'', ''public'', ''archive'') AND p.prokind = ''f'' GROUP BY n.nspname, p.proname, t.event_object_table, t.trigger_name ORDER BY 1, 2;';

COMMENT ON VIEW registry.v_admin_toolbox IS 'A menu of ready-to-copy admin queries';
