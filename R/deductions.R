# Points deductions (and restorations) from data/point_deductions.csv.
#
# Each row is one change to a team's points on the date it took effect, so a
# deduction that was later cut on appeal appears as two rows (e.g. Everton
# 2023/24: -10 on 17 Nov 2023, +4 on 26 Feb 2024, -2 on 8 Apr 2024 = -8).
# That lets a backtest use only what was known on a given date.
# Team names are PitchAPI names. Sources are in the file.

suppressPackageStartupMessages(library(dplyr))

deductions_path <- file.path("data", "point_deductions.csv")

read_deductions <- function(league) {
  if (!file.exists(deductions_path)) {
    return(tibble(team = character(), season = character(), points_change = numeric(), date_applied = as.Date(character())))
  }
  readr::read_csv(deductions_path,
    show_col_types = FALSE,
    col_types = readr::cols(date_applied = readr::col_date(), points_change = readr::col_double(), .default = "c")
  ) |>
    filter(.data$league == !!league)
}

# Net points change per team for one season, counting only changes applied
# before `as_of` (default: all of them). Returns tibble(team, points_change).
deductions_as_of <- function(league, season, as_of = as.Date("9999-12-31")) {
  read_deductions(league) |>
    filter(.data$season == !!season, date_applied < as_of) |>
    group_by(team) |>
    summarise(points_change = sum(points_change), .groups = "drop")
}

# Stop if a deduction names a team that isn't in that season's fixtures
# (usually a name that doesn't match PitchAPI's spelling).
check_deduction_teams <- function(league, matches) {
  d <- read_deductions(league)
  for (i in seq_len(nrow(d))) {
    teams <- unique(c(matches$home_team[matches$season == d$season[i]], matches$away_team[matches$season == d$season[i]]))
    if (length(teams) > 0 && !d$team[i] %in% teams) {
      stop(sprintf("point_deductions.csv: '%s' not found in %s %s fixtures", d$team[i], league, d$season[i]))
    }
  }
  invisible(TRUE)
}
