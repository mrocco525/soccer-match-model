# xG data diagnostic: compare leagues' shot and xG data, season by season.
#
# Usage: Rscript R/xg_diagnostic.R laliga premier_league serie_a
#
# Written to check whether Serie A's weak xG-model result comes from the
# data (missing shots, odd penalty xG, a season with a different feed) or is
# a real finding. Reads only data/processed/ CSVs; makes no API calls.
#
# Outputs (output/xg_diagnostic/):
#   by_season.csv       shots, xG, goals, penalties, own goals per league-season
#   situations.csv      shot counts and mean xG by situation label
#   split_half.csv      does first-half-season xG difference predict
#                       second-half points better than goal difference?

source("R/config.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
  library(purrr)
})

read_league <- function(lg) {
  dir <- processed_dir(lg)
  matches <- read_csv(file.path(dir, "matches.csv"), show_col_types = FALSE)
  # Older processed files may predate the is_league_match flag.
  if (!"is_league_match" %in% names(matches)) matches$is_league_match <- TRUE
  league_ids <- matches$match_id[matches$is_played & matches$is_league_match]
  list(
    matches = filter(matches, match_id %in% league_ids),
    shots = read_csv(file.path(dir, "shots.csv"), show_col_types = FALSE) |> filter(match_id %in% league_ids),
    tms = read_csv(file.path(dir, "team_match_stats.csv"),
      show_col_types = FALSE,
      col_select = c(
        season, match_id, date, team_id, team, goals_for, goals_against, shots, xg, xg_against,
        shots_available
      )
    ) |>
      filter(match_id %in% league_ids)
  )
}

season_summary <- function(lg, d) {
  shots <- d$shots |> left_join(distinct(d$tms, match_id, season), by = "match_id")
  # Goals the shot data accounts for, per team-match. An own goal sits in the
  # feed under the defending team (is_own_goal), so it is credited to the
  # opponent here. Any goal still unexplained after that would mean a shot is
  # missing from the feed.
  # Tables built before the flag existed: apply the same rule as snapshot.R.
  if (!"is_own_goal" %in% names(shots)) {
    shots$is_own_goal <- shots$event_type == "Goal" & shots$x < 50 & coalesce(shots$xg, 0) == 0 & is.na(shots$xgot)
  }
  # Every (match, team, opponent) pair, to hand each own goal to the opponent.
  opp <- d$tms |>
    select(match_id, team_id) |>
    inner_join(rename(d$tms |> select(match_id, team_id), opponent_id = team_id),
      by = "match_id",
      relationship = "many-to-many"
    ) |>
    filter(team_id != opponent_id)
  own_goals_for <- shots |>
    filter(is_own_goal) |>
    count(match_id, opponent_id = team_id, name = "own_goals_for") |>
    inner_join(opp, by = c("match_id", "opponent_id")) |>
    select(match_id, team_id, own_goals_for)
  shot_goals <- shots |>
    filter(!is_own_goal) |>
    group_by(match_id, team_id) |>
    summarise(shot_goals = sum(event_type == "Goal"), .groups = "drop") |>
    full_join(own_goals_for, by = c("match_id", "team_id")) |>
    mutate(shot_goals = coalesce(shot_goals, 0L) + coalesce(own_goals_for, 0L)) |>
    select(match_id, team_id, shot_goals, own_goals_for)
  tm <- d$tms |>
    left_join(shot_goals, by = c("match_id", "team_id")) |>
    mutate(shot_goals = coalesce(shot_goals, 0L), unexplained = goals_for - shot_goals)
  pens <- shots |> filter(situation == "Penalty")

  per_season_shots <- shots |>
    group_by(season) |>
    summarise(
      n_shots = n(),
      xg_per_shot = mean(xg, na.rm = TRUE),
      shots_xg_na = sum(is.na(xg)),
      shots_xg_over_1 = sum(xg > 1, na.rm = TRUE),
      .groups = "drop"
    )
  pen_stats <- pens |>
    group_by(season) |>
    summarise(pens = n(), pen_xg_mean = mean(xg), pen_goals = sum(event_type == "Goal"), .groups = "drop")

  tm |>
    group_by(season) |>
    summarise(
      matches = n_distinct(match_id),
      shots_per_match = sum(shots) / matches,
      xg_per_match = sum(xg) / matches,
      goals_per_match = sum(goals_for) / matches,
      goals_minus_xg_per_match = (sum(goals_for) - sum(xg)) / matches,
      goals_to_xg_ratio = sum(goals_for) / sum(xg),
      team_matches_zero_shots = sum(shots == 0),
      matches_shots_missing = n_distinct(match_id[!shots_available]),
      own_goals = sum(own_goals_for, na.rm = TRUE),
      # After crediting own goals, both of these should be 0:
      # goals with no matching shot (missing shots in the feed) ...
      goals_unexplained = sum(pmax(unexplained, 0)),
      # ... and team-matches with more goal shots than goals.
      team_matches_shot_goals_exceed_goals = sum(unexplained < 0),
      cor_xg_goals_team_match = cor(xg, goals_for),
      .groups = "drop"
    ) |>
    left_join(select(per_season_shots, season, xg_per_shot, shots_xg_na, shots_xg_over_1), by = "season") |>
    left_join(pen_stats, by = "season") |>
    mutate(pens_per_match = pens / matches, pen_conversion = pen_goals / pens, league = lg, .before = 1)
}

situation_summary <- function(lg, d) {
  d$shots |>
    group_by(situation) |>
    summarise(shots = n(), mean_xg = mean(xg, na.rm = TRUE), goals = sum(event_type == "Goal"), .groups = "drop") |>
    mutate(league = lg, share = shots / sum(shots), conversion = goals / shots, .before = 1)
}

# Split-half test, per season: rank teams on matches 1-19 by goal difference
# per match and by xG difference per match, then correlate each with points
# per match over the rest of the season. If xG carries signal about future
# results, its correlation should be at least as high as goal difference's.
split_half <- function(lg, d) {
  d$tms |>
    group_by(season, team) |>
    arrange(date, .by_group = TRUE) |>
    mutate(
      half = if_else(row_number() <= 19, "first", "second"),
      pts = case_when(goals_for > goals_against ~ 3, goals_for == goals_against ~ 1, TRUE ~ 0)
    ) |>
    group_by(season, team, half) |>
    summarise(gd = mean(goals_for - goals_against), xgd = mean(xg - xg_against), ppm = mean(pts), n = n(), .groups = "drop") |>
    pivot_wider(names_from = half, values_from = c(gd, xgd, ppm, n)) |>
    filter(!is.na(ppm_second), n_second >= 10) |>
    group_by(season) |>
    summarise(
      teams = n(), r_gd_first_vs_ppm_second = cor(gd_first, ppm_second),
      r_xgd_first_vs_ppm_second = cor(xgd_first, ppm_second), .groups = "drop"
    ) |>
    mutate(league = lg, .before = 1)
}

run_xg_diagnostic <- function(lgs) {
  out <- ensure_dir(file.path("output", "xg_diagnostic"))
  data <- set_names(map(lgs, read_league), lgs)
  by_season <- imap_dfr(data, \(d, lg) season_summary(lg, d))
  situations <- imap_dfr(data, \(d, lg) situation_summary(lg, d))
  halves <- imap_dfr(data, \(d, lg) split_half(lg, d))
  write_csv(by_season, file.path(out, "by_season.csv"))
  write_csv(situations, file.path(out, "situations.csv"))
  write_csv(halves, file.path(out, "split_half.csv"))
  options(width = 250)
  print(by_season |> mutate(across(where(is.double), \(v) round(v, 3))), n = Inf, width = Inf)
  print(situations |> mutate(across(where(is.double), \(v) round(v, 3))), n = Inf, width = Inf)
  print(halves |> mutate(across(where(is.double), \(v) round(v, 3))), n = Inf, width = Inf)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_xg_diagnostic(if (length(args) > 0) args else c("laliga", "premier_league", "serie_a"))
}
