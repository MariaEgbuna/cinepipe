import requests
import psycopg2
import sys
import os
import time

# --- CONFIGURATION ---
TMDB_API_KEY = os.getenv("TMDB_API_KEY")

if not TMDB_API_KEY:
    print("Error: TMDB_API_KEY not found. Make sure it's set in ~/.psql_secrets.env")
    sys.exit(1)

DB_PARAMS = {
    "dbname": os.getenv("PGDATABASE", "cinepipe"),
    "user":     os.getenv("PGUSER", "postgres"),
    "password": os.getenv("PGPASSWORD"),
    "host":     os.getenv("PGHOST", "localhost"),
    "port":     os.getenv("PGPORT", "5432"),
    "options":  os.getenv("PGOPTIONS", "-c search_path=registry")
}

if not DB_PARAMS["password"]:
    print("Error: PGPASSWORD not set. Make sure you've run dbctx (cinepipe|supabase) first.")
    sys.exit(1)

# Supabase is the source of truth. A change made on the laptop would be
# removed by the next sync, so this script only runs against Supabase.
if not DB_PARAMS["host"].endswith((".supabase.com", ".supabase.co")):
    print(f"Error: this script only runs on Supabase, but PGHOST is '{DB_PARAMS['host']}'.")
    print("Run dbctx supabase first, then run this script again.")
    sys.exit(1)

REQUEST_DELAY = 0.3

# Movie and Series differ only in the TMDB address and the table they live in
MEDIA = [
    {"type": "Movie",  "plural": "Movies", "endpoint": "movie", "table": "registry.movie_metadata"},
    {"type": "Series", "plural": "Series", "endpoint": "tv",    "table": "registry.series_metadata"},
]


def get_titles_without_poster(conn, table):
    """Returns (tmdb_id, title) for every title that has no poster saved yet."""
    cur = conn.cursor()
    try:
        cur.execute(f"""
            SELECT tmdb_id, title
            FROM {table}
            WHERE poster_path IS NULL AND tmdb_id IS NOT NULL
            ORDER BY title;
        """)
        return cur.fetchall()
    finally:
        cur.close()


def get_tmdb_poster(endpoint, tmdb_id):
    """
    Asks TMDB for one title. Returns (poster_path, error).
    poster_path is None when TMDB has no poster for it.
    """
    try:
        res = requests.get(
            f"https://api.themoviedb.org/3/{endpoint}/{tmdb_id}",
            params={"api_key": TMDB_API_KEY},
            timeout=30
        )
        data = res.json()
    except Exception as e:
        return None, f"TMDB connection error: {e}"

    if res.status_code != 200:
        return None, f"TMDB said: {data.get('status_message', res.status_code)}"

    return data.get("poster_path"), None


def save_poster(conn, media_type, tmdb_id, poster_path):
    """Saves one poster through the set_poster procedure, then commits."""
    cur = conn.cursor()
    try:
        cur.execute("CALL registry.set_poster(%s, %s, %s)", (media_type, tmdb_id, poster_path))
        conn.commit()
    finally:
        cur.close()


def main():
    try:
        conn = psycopg2.connect(**DB_PARAMS)
    except Exception as e:
        print(f"Could not connect to database: {e}")
        sys.exit(1)

    print(f"Connected to '{DB_PARAMS['dbname']}' on {DB_PARAMS['host']}.\n")

    saved = []
    no_poster = []
    failed = []

    for media in MEDIA:
        try:
            titles = get_titles_without_poster(conn, media["table"])
        except Exception as e:
            print(f"Could not read the {media['type']} list: {e}")
            conn.close()
            sys.exit(1)

        total = len(titles)
        print(f"--- {media['plural']} without a poster: {total} ---")

        for index, (tmdb_id, title) in enumerate(titles, start=1):
            print(f"[{index}/{total}] {title} (ID {tmdb_id})... ", end="", flush=True)

            poster_path, error = get_tmdb_poster(media["endpoint"], tmdb_id)

            if error:
                print(f"FAILED ({error})")
                failed.append((media["type"], title, tmdb_id, error))
            elif poster_path is None:
                print("TMDB has no poster")
                no_poster.append((media["type"], title, tmdb_id))
            else:
                try:
                    save_poster(conn, media["type"], tmdb_id, poster_path)
                    print(f"saved {poster_path}")
                    saved.append(title)
                except Exception as e:
                    conn.rollback()
                    print(f"FAILED ({e})")
                    failed.append((media["type"], title, tmdb_id, str(e)))

            time.sleep(REQUEST_DELAY)
        print("")

    conn.close()

    # --- Final summary ---
    print("=" * 40)
    print(f"Done: {len(saved)} saved, {len(no_poster)} without a TMDB poster, {len(failed)} failed.")
    if no_poster:
        print("\nTMDB has no poster for:")
        for media_type, title, tmdb_id in no_poster:
            print(f"  - {title} ({media_type}, ID {tmdb_id})")
    if failed:
        print("\nFailed:")
        for media_type, title, tmdb_id, reason in failed:
            print(f"  - {title} ({media_type}, ID {tmdb_id}): {reason}")
    if saved:
        print("\nNext: run sync_supabase.py to copy the new posters to your laptop.")


if __name__ == "__main__":
    main()
