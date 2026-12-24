# Data store: load processed CSVs into a local DuckDB file and run checks.
#
# Usage: Rscript R/data_store.R laliga
#
# DuckDB is a single-file analytical database (like SQLite, but built for
# column scans and aggregations). Every table has a `league` column; loading a
# league deletes that league's rows and re-inserts them, so reruns are safe and
# other leagues are untouched. The schema is documented in docs/schema.md.
#
# Checks fail loudly: any failure stops the script with an error listing every
# failed check, so a bad snapshot never flows into the models.

source("R/config.R")
suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(dplyr)
  library(readr)
})

# ---- Schema --------------------------------------------------------------------
# Typed DDL for the fixed columns. team_match_stats also carries the PitchAPI
# advanced metrics (xT, VAEP, passing, pressing...); their set can differ by
# league or season, so they are added as DOUBLE columns when first seen.

schema_sql <- list(
  matches = "
    CREATE TABLE IF NOT EXISTS matches (
      league        VARCHAR NOT NULL,
      season        VARCHAR NOT NULL,   -- '2021/2022'
      match_id      VARCHAR NOT NULL,   -- PitchAPI id, 'm_...'
      date          DATE,               -- PitchAPI date (UTC)
      time_utc      VARCHAR,
      status        VARCHAR,            -- finished / upcoming / postponed ...
      home_team_id  VARCHAR,
      home_team     VARCHAR,
      away_team_id  VARCHAR,
      away_team     VARCHAR,
      home_goals    INTEGER,            -- NULL until played
      away_goals    INTEGER,
      is_played     BOOLEAN,            -- finished and both scores present
      is_league_match BOOLEAN,          -- FALSE for extra fixtures such as play-offs
      PRIMARY KEY (league, match_id)
    )",
  shots = "
    CREATE TABLE IF NOT EXISTS shots (
      league        VARCHAR NOT NULL,
      match_id      VARCHAR NOT NULL,
      period        VARCHAR,            -- FirstHalf / SecondHalf
      shot_id       VARCHAR NOT NULL,
      team_id       VARCHAR,
      player_id     VARCHAR,
      player_name   VARCHAR,
      minute        INTEGER,
      x             DOUBLE,             -- pitch coordinates from PitchAPI
      y             DOUBLE,
      xg            DOUBLE,             -- expected goals of the shot
      xgot          DOUBLE,             -- expected goals on target (0 if off target)
      is_on_target  BOOLEAN,            -- on target and not blocked
      is_inside_box BOOLEAN,
      shot_type     VARCHAR,            -- LeftFoot / RightFoot / Header ...
      situation     VARCHAR,            -- RegularPlay / SetPiece / Penalty ...
      event_type    VARCHAR,            -- Goal / Miss / AttemptSaved / Post ...
      is_own_goal   BOOLEAN,            -- own goal, logged as a shot by the defending team
      PRIMARY KEY (league, shot_id)
    )",
  team_match_stats = "
    CREATE TABLE IF NOT EXISTS team_match_stats (
      league                   VARCHAR NOT NULL,
      season                   VARCHAR NOT NULL,
      match_id                 VARCHAR NOT NULL,
      date                     DATE,
      team_id                  VARCHAR NOT NULL,
      team                     VARCHAR,
      opponent_id              VARCHAR,
      opponent                 VARCHAR,
      is_home                  BOOLEAN,
      goals_for                INTEGER,
      goals_against            INTEGER,
      shots                    DOUBLE,
      shots_on_target          DOUBLE,
      xg                       DOUBLE, -- sum of shot xG for this team
      xgot                     DOUBLE,
      shots_against            DOUBLE,
      shots_on_target_against  DOUBLE,
      xg_against               DOUBLE,
      xgot_against             DOUBLE,
      shots_available          BOOLEAN, -- shots response exists for the match
      PRIMARY KEY (league, match_id, team_id)
    )",
  odds = "
    CREATE TABLE IF NOT EXISTS odds (
      league          VARCHAR NOT NULL,
      season          VARCHAR NOT NULL,
      match_id        VARCHAR NOT NULL, -- joined PitchAPI match
      fd_date         DATE,             -- football-data date (UK)
      fd_home         VARCHAR,          -- football-data team names
      fd_away         VARCHAR,
      fd_home_goals   INTEGER,
      fd_away_goals   INTEGER,
      date_diff_days  DOUBLE,           -- fd_date minus PitchAPI date
      date_check_ok   BOOLEAN,          -- within one day
      market_source   VARCHAR,          -- pinnacle_close / avg_close / betfair_exchange_close
      market_p_home   DOUBLE,           -- closing no-vig probabilities
      market_p_draw   DOUBLE,
      market_p_away   DOUBLE,
      market_margin   DOUBLE,           -- bookmaker overround
      PSCH DOUBLE, PSCD DOUBLE, PSCA DOUBLE,
      AvgCH DOUBLE, AvgCD DOUBLE, AvgCA DOUBLE,
      BFECH DOUBLE, BFECD DOUBLE, BFECA DOUBLE,
      PRIMARY KEY (league, match_id)
    )"
)

# Read a processed CSV with types that match the DDL above.
read_processed <- function(league, table) {
  file <- file.path(processed_dir(league), paste0(table, ".csv"))
  if (!file.exists(file)) stop("Missing processed file: ", file, ". Run R/snapshot.R first.")
  # Only name parsers for columns this file actually has (readr warns otherwise).
  header <- names(read_csv(file, n_max = 0, show_col_types = FALSE))
  wanted <- list(match_id = col_character(), shot_id = col_character(), date = col_date(), fd_date = col_date())
  types <- do.call(cols, c(wanted[intersect(names(wanted), header)], list(.default = col_guess())))
  read_csv(file, show_col_types = FALSE, guess_max = 100000, col_types = types)
}

# Replace one league's rows in a table. New numeric columns (advanced stats a
# previous league didn't have) are added first so the insert lines up.
replace_league_rows <- function(con, table, df, league) {
  existing <- dbListFields(con, table)
  for (col in setdiff(names(df), existing)) {
    dbExecute(con, sprintf('ALTER TABLE %s ADD COLUMN "%s" DOUBLE', table, col))
  }
  dbExecute(con, sprintf("DELETE FROM %s WHERE league = ?", table), params = list(league))
  # Missing columns are filled with NA so column order matches the table.
  for (col in setdiff(dbListFields(con, table), names(df))) df[[col]] <- NA
  dbAppendTable(con, table, df[, dbListFields(con, table)])
}

load_league <- function(league, con) {
  for (sql in schema_sql) dbExecute(con, sql)
  # Columns added after a database was first created. CREATE TABLE IF NOT
  # EXISTS doesn't touch an existing table, so add them explicitly.
  dbExecute(con, "ALTER TABLE matches ADD COLUMN IF NOT EXISTS is_league_match BOOLEAN")
  dbExecute(con, "ALTER TABLE shots ADD COLUMN IF NOT EXISTS is_own_goal BOOLEAN")
  dbBegin(con)
  for (table in names(schema_sql)) {
    df <- read_processed(league, table)
    if (!"league" %in% names(df)) df <- mutate(df, league = league, .before = 1)
    replace_league_rows(con, table, df, league)
    message(sprintf("  loaded %-17s %7d rows", table, nrow(df)))
  }
  dbCommit(con)
}

# ---- Checks ----------------------------------------------------------------------
# Each check is a SQL query that returns the offending rows; zero rows = pass.

check_sql <- list(
  "duplicate match ids in matches" = "
    SELECT match_id, COUNT(*) AS n FROM matches WHERE league = ?
    GROUP BY match_id HAVING COUNT(*) > 1",
  "duplicate shot ids" = "
    SELECT shot_id, COUNT(*) AS n FROM shots WHERE league = ?
    GROUP BY shot_id HAVING COUNT(*) > 1",
  # Catches a cache file read for the wrong match (e.g. two match ids that
  # differ only in letter case sharing one file on Windows).
  "shot by a team not playing in that match" = "
    SELECT s.match_id, s.shot_id, s.team_id FROM shots s
    JOIN matches m ON m.league = s.league AND m.match_id = s.match_id
    WHERE s.league = ? AND s.team_id NOT IN (m.home_team_id, m.away_team_id)",
  "played match without exactly 2 team rows" = "
    SELECT m.match_id, COUNT(t.team_id) AS n_rows
    FROM matches m LEFT JOIN team_match_stats t
      ON t.league = m.league AND t.match_id = m.match_id
    WHERE m.league = ? AND m.is_played
    GROUP BY m.match_id HAVING COUNT(t.team_id) <> 2",
  "same home/away pair twice in a season among league matches" = "
    SELECT season, home_team, away_team, COUNT(*) AS n FROM matches
    WHERE league = ? AND is_league_match
    GROUP BY season, home_team, away_team HAVING COUNT(*) > 1",
  "duplicate match ids in odds" = "
    SELECT match_id, COUNT(*) AS n FROM odds WHERE league = ?
    GROUP BY match_id HAVING COUNT(*) > 1",
  "scores differ between PitchAPI and football-data" = "
    SELECT m.match_id, m.home_team, m.away_team, m.home_goals, m.away_goals,
           o.fd_home_goals, o.fd_away_goals
    FROM matches m JOIN odds o ON o.league = m.league AND o.match_id = m.match_id
    WHERE m.league = ? AND m.is_played AND o.fd_home_goals IS NOT NULL
      AND (m.home_goals <> o.fd_home_goals OR m.away_goals <> o.fd_away_goals)",
  # Awarded results aren't modelled and have no shots download.
  "played match missing xG" = "
    SELECT t.match_id, t.team, t.xg, t.shots_available FROM team_match_stats t
    JOIN matches m ON m.league = t.league AND m.match_id = t.match_id
    WHERE t.league = ? AND m.status <> 'awarded'
      AND (NOT t.shots_available OR t.xg IS NULL)",
  "xG outside 0-10 per team-match" = "
    SELECT match_id, team, xg FROM team_match_stats
    WHERE league = ? AND (xg < 0 OR xg > 10)",
  # football-data can lag PitchAPI by a few days, so only matches more than
  # a week old must have a closing line.
  "played match (over 7 days old) without market probabilities" = "
    SELECT m.match_id, m.season, m.date, m.home_team, m.away_team
    FROM matches m LEFT JOIN odds o ON o.league = m.league AND o.match_id = m.match_id
    WHERE m.league = ? AND m.is_played AND m.is_league_match
      AND m.date < CURRENT_DATE - INTERVAL 7 DAY
      AND o.market_p_home IS NULL",
  "market probabilities don't sum to 1" = "
    SELECT match_id, market_p_home + market_p_draw + market_p_away AS total FROM odds
    WHERE league = ? AND market_p_home IS NOT NULL
      AND ABS(market_p_home + market_p_draw + market_p_away - 1) > 1e-6"
)

run_checks <- function(league, con) {
  failures <- list()
  for (name in names(check_sql)) {
    bad <- dbGetQuery(con, check_sql[[name]], params = list(league))
    status <- if (nrow(bad) == 0) "PASS" else sprintf("FAIL (%d rows)", nrow(bad))
    message(sprintf("  %-62s %s", name, status))
    if (nrow(bad) > 0) failures[[name]] <- bad
  }
  if (length(failures) > 0) {
    for (name in names(failures)) {
      message("\nFailed: ", name)
      print(utils::head(failures[[name]], 10))
    }
    stop(sprintf("%d data check(s) failed for %s. Fix the snapshot before modelling.", length(failures), league))
  }
  message("All checks passed.")
  invisible(TRUE)
}

# ---- Read helpers used by the model scripts ----------------------------------

# Returns the three tables the models need for one league. Opened read-only
# so several scripts can read at once.
load_model_data <- function(league) {
  con <- dbConnect(duckdb(), duckdb_path, read_only = TRUE)
  on.exit(dbDisconnect(con, shutdown = TRUE))
  q <- function(sql) as_tibble(dbGetQuery(con, sql, params = list(league)))
  list(
    matches = q("SELECT * FROM matches WHERE league = ? ORDER BY date, match_id"),
    team_match_stats = q("
      SELECT league, season, match_id, date, team_id, team, opponent_id, is_home,
             goals_for, goals_against, xg, xg_against
      FROM team_match_stats WHERE league = ?"),
    odds = q("
      SELECT match_id, market_source, market_p_home, market_p_draw, market_p_away
      FROM odds WHERE league = ?")
  )
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  league <- if (length(args) >= 1) args[1] else "laliga"
  con <- dbConnect(duckdb(), duckdb_path)
  message("Loading ", league, " into ", duckdb_path)
  load_league(league, con)
  message("Running checks...")
  ok <- tryCatch(run_checks(league, con), finally = dbDisconnect(con, shutdown = TRUE))
}
