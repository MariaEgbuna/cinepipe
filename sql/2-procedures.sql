-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.add_metadata                                       ║
-- ║  Registers a new series or movie in the catalogue            ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         type (Movie or Series), title, year and       ║
-- ║                tmdb_id. Optional: country (default US),      ║
-- ║                extra info, runtime, genres. Series also take ║
-- ║                status, year completed, seasons, episodes and ║
-- ║                seasons watched before logging. Movies also   ║
-- ║                take a flag for watched before logging        ║
-- ║                (default false).                              ║
-- ║  EXTRA_INFO    the platform for a series, or the director    ║
-- ║                for a movie                                   ║
-- ║  HOW IT WORKS  Checks the type and that tmdb_id is given.    ║
-- ║                Looks for the same tmdb_id in that library.   ║
-- ║                If it is already there, it prints a notice    ║
-- ║                and does nothing. If not, it adds the new     ║
-- ║                row.                                          ║
-- ║  STOPS WHEN    tmdb_id is missing, or the type is not Movie  ║
-- ║                or Series                                     ║
-- ║  NOTE          Type is not case sensitive. A series status   ║
-- ║                defaults to Returning. The movie or series    ║
-- ║                code is made by the trigger                   ║
-- ║                fn_process_metadata. A movie with the flag    ║
-- ║                set has its first log marked as a rewatch.    ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE registry.add_metadata(
    p_type           TEXT, 
    p_title          TEXT, 
    p_year           INTEGER, 
    p_country        TEXT DEFAULT 'US',
    p_extra_info     TEXT DEFAULT 'Unknown', -- Acts as Platform for Series and Director for movies
    p_runtime        INTEGER DEFAULT NULL,
    p_genres         TEXT[] DEFAULT NULL, 
    p_tmdb_id        INTEGER DEFAULT NULL,
    p_status         TEXT DEFAULT NULL,
    p_completed      INTEGER DEFAULT NULL, 
    p_seasons        INTEGER DEFAULT NULL, 
    p_episodes       INTEGER DEFAULT NULL, 
    p_seasons_pre_log INTEGER DEFAULT 0,
    p_watched_pre_log BOOLEAN DEFAULT FALSE
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_exists BOOLEAN;
    v_type   TEXT := UPPER(p_type);
BEGIN
    IF p_tmdb_id IS NULL THEN
        RAISE EXCEPTION 'Registration failed: tmdb_id is required and cannot be NULL.';
    END IF;

    -- Duplicate check based on TMDB ID
    IF v_type = 'SERIES' THEN
        SELECT EXISTS (SELECT 1 FROM registry.series_metadata WHERE tmdb_id = p_tmdb_id) INTO v_exists;
    ELSIF v_type = 'MOVIE' THEN
        SELECT EXISTS (SELECT 1 FROM registry.movie_metadata WHERE tmdb_id = p_tmdb_id) INTO v_exists;
    ELSE
        RAISE EXCEPTION 'Invalid media type: %. Use "MOVIE" or "SERIES".', v_type;
    END IF;

    IF v_exists THEN
        RAISE NOTICE '% (%) is already in the % library.', p_title, p_year, v_type;
        RETURN;
    END IF;
    
    IF v_type = 'SERIES' THEN
        INSERT INTO registry.series_metadata (
            title, country, year_released, year_completed, total_seasons, total_episodes, 
            avg_runtime, genres, platform, status, seasons_pre_log, tmdb_id
        )
        VALUES (
            p_title, p_country, p_year::SMALLINT, p_completed::SMALLINT, p_seasons::SMALLINT, 
            p_episodes::SMALLINT, p_runtime::SMALLINT, p_genres, p_extra_info, 
            COALESCE(p_status, 'Returning'), p_seasons_pre_log::SMALLINT, p_tmdb_id
        );
    ELSE
        INSERT INTO registry.movie_metadata (
            title, year_released, country, director, 
            runtime_mins, genres, tmdb_id, watched_pre_log
        )
        VALUES (
            p_title, p_year::SMALLINT, p_country, p_extra_info, 
			p_runtime::SMALLINT,  p_genres, p_tmdb_id,
			COALESCE(p_watched_pre_log, FALSE)
        );
    END IF;

    RAISE NOTICE '% (%) registered successfully as %.', p_title, p_year, v_type;
END;
$procedure$;

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.set_poster                                         ║
-- ║  Saves or clears the poster of a movie or series             ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         type (Movie or Series), tmdb_id and the       ║
-- ║                poster path, like /abc123.jpg. A blank path   ║
-- ║                clears the poster.                            ║
-- ║  HOW IT WORKS  Finds the movie or series by tmdb_id. If its  ║
-- ║                poster is already the same, it prints a       ║
-- ║                notice and does nothing. If not, it saves the ║
-- ║                new path.                                     ║
-- ║  STOPS WHEN    tmdb_id is missing, the type is not Movie or  ║
-- ║                Series, the path does not start with a slash, ║
-- ║                or no title has that tmdb_id                  ║
-- ║  NOTE          Only the end of the TMDB image address is     ║
-- ║                stored, never the picture. The trigger        ║
-- ║                fn_process_metadata refreshes last_updated.   ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE registry.set_poster(
    p_type        TEXT,
    p_tmdb_id     INTEGER,
    p_poster_path TEXT
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_type  TEXT := UPPER(p_type);
    v_path  TEXT := NULLIF(TRIM(p_poster_path), '');
    v_title TEXT;
    v_old   TEXT;
BEGIN
    IF p_tmdb_id IS NULL THEN
        RAISE EXCEPTION 'Poster not saved: tmdb_id is required and cannot be NULL.';
    END IF;
 
    IF v_path IS NOT NULL AND v_path !~ '^/[A-Za-z0-9_.-]+$' THEN
        RAISE EXCEPTION 'Poster not saved: "%" is not a valid poster path. It should look like /abc123.jpg.', v_path;
    END IF;
 
    IF v_type = 'MOVIE' THEN
        SELECT title, poster_path INTO v_title, v_old
        FROM registry.movie_metadata WHERE tmdb_id = p_tmdb_id;
    ELSIF v_type = 'SERIES' THEN
        SELECT title, poster_path INTO v_title, v_old
        FROM registry.series_metadata WHERE tmdb_id = p_tmdb_id;
    ELSE
        RAISE EXCEPTION 'Invalid media type: %. Use "MOVIE" or "SERIES".', v_type;
    END IF;
 
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Poster not saved: no % with tmdb_id % in the library.', v_type, p_tmdb_id;
    END IF;
 
    -- Nothing to change, so last_updated is left alone
    IF v_old IS NOT DISTINCT FROM v_path THEN
        RAISE NOTICE 'Poster for % is already up to date.', v_title;
        RETURN;
    END IF;
 
    IF v_type = 'MOVIE' THEN
        UPDATE registry.movie_metadata SET poster_path = v_path WHERE tmdb_id = p_tmdb_id;
    ELSE
        UPDATE registry.series_metadata SET poster_path = v_path WHERE tmdb_id = p_tmdb_id;
    END IF;
 
    IF v_path IS NULL THEN
        RAISE NOTICE 'Poster for % cleared.', v_title;
    ELSE
        RAISE NOTICE 'Poster for % saved.', v_title;
    END IF;
END;
$procedure$;

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.set_backdrop                                       ║
-- ║  Saves or clears the wide picture of a movie or series       ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         type (Movie or Series), tmdb_id and the       ║
-- ║                backdrop path, like /abc123.jpg. A blank path ║
-- ║                clears it.                                    ║
-- ║  HOW IT WORKS  Finds the movie or series by tmdb_id and      ║
-- ║                saves the path only if it is different.       ║
-- ║  STOPS WHEN    tmdb_id is missing, the type is not Movie or  ║
-- ║                Series, the path does not start with a slash, ║
-- ║                or no title has that tmdb_id                  ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE registry.set_backdrop(
    p_type          TEXT,
    p_tmdb_id       INTEGER,
    p_backdrop_path TEXT
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_type TEXT := UPPER(p_type);
    v_path TEXT := NULLIF(TRIM(p_backdrop_path), '');
BEGIN
    IF p_tmdb_id IS NULL THEN
        RAISE EXCEPTION 'Wide picture not saved: tmdb_id is required and cannot be NULL.';
    END IF;

    IF v_path IS NOT NULL AND v_path !~ '^/[A-Za-z0-9_.-]+$' THEN
        RAISE EXCEPTION 'Wide picture not saved: "%" is not a valid path. It should look like /abc123.jpg.', v_path;
    END IF;

    IF v_type = 'MOVIE' THEN
        PERFORM 1 FROM registry.movie_metadata WHERE tmdb_id = p_tmdb_id;
    ELSIF v_type = 'SERIES' THEN
        PERFORM 1 FROM registry.series_metadata WHERE tmdb_id = p_tmdb_id;
    ELSE
        RAISE EXCEPTION 'Invalid media type: %. Use "MOVIE" or "SERIES".', v_type;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Wide picture not saved: no % with tmdb_id % in the library.', v_type, p_tmdb_id;
    END IF;

    IF v_type = 'MOVIE' THEN
        UPDATE registry.movie_metadata SET backdrop_path = v_path
        WHERE tmdb_id = p_tmdb_id AND backdrop_path IS DISTINCT FROM v_path;
    ELSE
        UPDATE registry.series_metadata SET backdrop_path = v_path
        WHERE tmdb_id = p_tmdb_id AND backdrop_path IS DISTINCT FROM v_path;
    END IF;
END;
$procedure$;

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.set_synopsis                                       ║
-- ║  Saves or clears the synopsis of a movie or series           ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         type (Movie or Series), tmdb_id and the       ║
-- ║                synopsis text. A blank text clears the        ║
-- ║                synopsis.                                     ║
-- ║  HOW IT WORKS  Finds the movie or series by tmdb_id. If its  ║
-- ║                synopsis is already the same, it prints a     ║
-- ║                notice and does nothing. If not, it saves     ║
-- ║                the new text.                                 ║
-- ║  STOPS WHEN    tmdb_id is missing, the type is not Movie or  ║
-- ║                Series, or no title has that tmdb_id          ║
-- ║  NOTE          Extra spaces at the start and end of the text ║
-- ║                are removed before saving. The trigger        ║
-- ║                fn_process_metadata refreshes last_updated.   ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE registry.set_synopsis(
    p_type      TEXT,
    p_tmdb_id   INTEGER,
    p_synopsis  TEXT
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_type  TEXT := UPPER(p_type);
    v_text  TEXT := NULLIF(TRIM(p_synopsis), '');
    v_title TEXT;
    v_old   TEXT;
BEGIN
    IF p_tmdb_id IS NULL THEN
        RAISE EXCEPTION 'Synopsis not saved: tmdb_id is required and cannot be NULL.';
    END IF;

    IF v_type = 'MOVIE' THEN
        SELECT title, synopsis INTO v_title, v_old
        FROM registry.movie_metadata WHERE tmdb_id = p_tmdb_id;
    ELSIF v_type = 'SERIES' THEN
        SELECT title, synopsis INTO v_title, v_old
        FROM registry.series_metadata WHERE tmdb_id = p_tmdb_id;
    ELSE
        RAISE EXCEPTION 'Invalid media type: %. Use "MOVIE" or "SERIES".', v_type;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Synopsis not saved: no % with tmdb_id % in the library.', v_type, p_tmdb_id;
    END IF;

    -- Nothing to change, so last_updated is left alone
    IF v_old IS NOT DISTINCT FROM v_text THEN
        RAISE NOTICE 'Synopsis for % is already up to date.', v_title;
        RETURN;
    END IF;

    IF v_type = 'MOVIE' THEN
        UPDATE registry.movie_metadata SET synopsis = v_text WHERE tmdb_id = p_tmdb_id;
    ELSE
        UPDATE registry.series_metadata SET synopsis = v_text WHERE tmdb_id = p_tmdb_id;
    END IF;

    IF v_text IS NULL THEN
        RAISE NOTICE 'Synopsis for % cleared.', v_title;
    ELSE
        RAISE NOTICE 'Synopsis for % saved.', v_title;
    END IF;
END;
$procedure$;

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  public.extend_calendar                                      ║
-- ║  Adds new dates to the calendar up to the end of a year      ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         the target year                               ║
-- ║  HOW IT WORKS  Finds the last date already in dates_table,   ║
-- ║                then adds every day after it up to 31         ║
-- ║                December of the target year. Each row gets    ║
-- ║                the year, quarter, month, day name, day of    ║
-- ║                week number and a weekend flag.               ║
-- ║  STOPS WHEN    the calendar already reaches that year. It    ║
-- ║                prints a notice and adds nothing, so no       ║
-- ║                duplicates are made.                          ║
-- ║  NOTE          Run this before logging a date in a new year, ║
-- ║                because logs can only use dates that exist in ║
-- ║                the calendar.                                 ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE public.extend_calendar(target_year INT)
LANGUAGE plpgsql
AS $$
DECLARE
    current_max_date DATE;
    start_date DATE;
    end_date DATE;
BEGIN
    SELECT MAX(date_key) INTO current_max_date FROM public.dates_table;
    
    start_date := current_max_date + 1;
    end_date   := TO_DATE(target_year || '-12-31', 'YYYY-MM-DD');

    -- 3. Validation
    IF start_date > end_date THEN
        RAISE NOTICE 'The calendar is already populated through the end of %.', target_year;
        RETURN;
    END IF;

    INSERT INTO public.dates_table (
        date_key, 
        date_year, 
        quarters, 
        month_num, 
        month_short, 
        day_short, 
        day_of_week_index, 
        is_weekend
    )
    SELECT 
        gs::DATE AS date_key,
        EXTRACT(YEAR FROM gs)::SMALLINT AS date_year,
        EXTRACT(QUARTER FROM gs)::SMALLINT AS quarters,
        EXTRACT(MONTH FROM gs)::SMALLINT AS month_num,
        TO_CHAR(gs, 'Mon')::CHAR(3) AS month_short,
        TO_CHAR(gs, 'Dy')::CHAR(3) AS day_short,
        EXTRACT(ISODOW FROM gs)::SMALLINT AS day_of_week_index,
        CASE 
			WHEN EXTRACT(ISODOW FROM gs) IN (6, 7) THEN TRUE 
			ELSE FALSE 
		END AS is_weekend
    FROM generate_series(start_date, end_date, '1 day'::interval) AS gs;

    RAISE NOTICE 'Calendar successfully extended to % (% rows added).', end_date, (end_date - current_max_date);
END;
$$;

-- ╔══════════════════════════════════════════════════════════════╗
-- ║  registry.remove_metadata                                    ║
-- ║  Safely deletes a series or movie from the catalogue         ║
-- ╠══════════════════════════════════════════════════════════════╣
-- ║  TAKES         type (Movie or Series) and the item code      ║
-- ║  HOW IT WORKS  Finds the item by code. If it is not found,   ║
-- ║                it prints a notice and stops. If the item has ║
-- ║                an Ongoing log, it refuses. Otherwise it      ║
-- ║                deletes the item.                             ║
-- ║  STOPS WHEN    the type is not Movie or Series, or the item  ║
-- ║                has an Ongoing log                            ║
-- ║  NOTE          An audit trigger saves a copy of the deleted  ║
-- ║                row to the recycle bin automatically.         ║
-- ╚══════════════════════════════════════════════════════════════╝
CREATE OR REPLACE PROCEDURE registry.remove_metadata(
    p_type TEXT,
    p_code TEXT
)
LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_type      TEXT := UPPER(p_type);
    v_id        INTEGER;
    v_title     TEXT;
    v_ongoing   BOOLEAN;
BEGIN
    -- Resolve ID and title based on type
    IF v_type = 'MOVIE' THEN
        SELECT movie_id, title INTO v_id, v_title
          FROM registry.movie_metadata
         WHERE movie_code = p_code;

    ELSIF v_type = 'SERIES' THEN
        SELECT series_id, title INTO v_id, v_title
          FROM registry.series_metadata
         WHERE series_code = p_code;

    ELSE
        RAISE EXCEPTION 'Invalid type: %. Use "MOVIE" or "SERIES".', p_type;
    END IF;

    -- Record not found
    IF v_id IS NULL THEN
        RAISE NOTICE '% code "%" not found. Nothing to delete.', v_type, p_code;
        RETURN;
    END IF;

    -- Block deletion if active logs exist
    IF v_type = 'MOVIE' THEN
        SELECT EXISTS (
            SELECT 1 FROM watchlogs.movie_log
             WHERE movie_id = v_id AND watch_status = 'Ongoing'
        ) INTO v_ongoing;

    ELSIF v_type = 'SERIES' THEN
        SELECT EXISTS (
            SELECT 1 FROM watchlogs.series_log
             WHERE series_id = v_id AND watch_status = 'Ongoing'
        ) INTO v_ongoing;
    END IF;

    IF v_ongoing THEN
        RAISE EXCEPTION 'Cannot delete "%": there is an active Ongoing log entry.', v_title;
    END IF;

    -- Delete (audit trigger fires automatically)
    IF v_type = 'MOVIE' THEN
        DELETE FROM registry.movie_metadata WHERE movie_id = v_id;
    ELSIF v_type = 'SERIES' THEN
        DELETE FROM registry.series_metadata WHERE series_id = v_id;
    END IF;

    RAISE NOTICE '% "%" deleted successfully.', v_type, v_title;
END;
$procedure$;
