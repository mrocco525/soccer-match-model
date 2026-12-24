# Project settings shared by every script.
#
# The league is a parameter: every script takes a `league` key (e.g. "laliga")
# and looks up its PitchAPI id and football-data.co.uk file code here. To run
# another league later, fill in its pitchapi_league_id (or leave NA and let
# resolve_league_id() look it up by name) and add its rows to
# data/team_name_map.csv.

leagues <- data.frame(
  league = c("laliga", "premier_league", "bundesliga", "serie_a", "ligue_1"),
  pitchapi_name = c("LaLiga", "Premier League", "Bundesliga", "Serie A", "Ligue 1"),
  # Names repeat across countries (four "Premier League"s), so the country
  # code is needed to look an id up by name.
  pitchapi_country = c("ESP", "ENG", "GER", "ITA", "FRA"),
  pitchapi_league_id = c("l_0ErfuF", "l_4WFCIZ", "l_1Isor4", "l_0ALvwF", "l_3FJFUl"),
  fd_code = c("SP1", "E0", "D1", "I1", "F1"),
  stringsAsFactors = FALSE
)
# Team counts and relegation places change by season (Ligue 1 went from 20
# to 18 clubs in 2023/24), so they live in data/league_formats.csv; see
# league_format().

# Seasons in PitchAPI's format. The last one is the season in progress.
seasons <- c(
  "2021/2022", "2022/2023", "2023/2024",
  "2024/2025", "2025/2026", "2026/2027"
)
current_season <- "2026/2027"
backtest_seasons <- c("2022/2023", "2023/2024", "2024/2025", "2025/2026")

# PitchAPI free tier allows 15,000 calls a day. We stop at 12,000 to leave
# headroom, and count calls ourselves because quota headers aren't returned.
daily_call_cap <- 12000

# Paths, relative to the project root (scripts are run from there).
raw_dir <- function(league) file.path("data", "raw", league)
processed_dir <- function(league) file.path("data", "processed", league)
output_dir <- function(league) file.path("output", league)
duckdb_path <- file.path("data", "soccer.duckdb")
call_counter_path <- file.path("data", "raw", "_api_calls.csv")
team_map_path <- file.path("data", "team_name_map.csv")

league_info <- function(league) {
  row <- leagues[leagues$league == league, ]
  if (nrow(row) != 1) stop("Unknown league key: ", league)
  as.list(row)
}

league_formats_path <- file.path("data", "league_formats.csv")

# Format of one league-season: n_teams, n_relegated_direct (bottom places that
# go down automatically) and relegation_playoff_position (the place that plays
# a promotion/relegation play-off, NA if there is none). Stops if the season
# isn't listed, so a new season can't silently use last year's format.
league_format <- function(league, season) {
  formats <- utils::read.csv(league_formats_path, stringsAsFactors = FALSE)
  row <- formats[formats$league == league & formats$season == season, ]
  if (nrow(row) != 1) stop(sprintf("No row for %s %s in %s", league, season, league_formats_path))
  list(
    n_teams = as.integer(row$n_teams),
    n_relegated_direct = as.integer(row$n_relegated_direct),
    relegation_playoff_position = as.integer(row$relegation_playoff_position)
  )
}

# "2021/2022" -> "2122" (football-data.co.uk folder name)
fd_season_code <- function(season) {
  paste0(substr(season, 3, 4), substr(season, 8, 9))
}

# "2021/2022" -> "2021_2022" (safe for file names)
season_file_tag <- function(season) gsub("/", "_", season)

# "2021/2022" -> "2021/22" (for charts and tables)
season_label <- function(season) paste0(substr(season, 1, 5), substr(season, 8, 9))

ensure_dir <- function(path) {
  if (!dir.exists(path)) dir.create(path, recursive = TRUE)
  invisible(path)
}
