# Season-sim backtest: were past season simulations well calibrated?
#
# Usage: Rscript R/sim_backtest.R [league ...]   (default: all five leagues)
#
# Team counts and relegation places per season come from
# data/league_formats.csv (Ligue 1: 20 clubs and 4 down in 2022/23, 18 clubs
# from 2023/24). "Relegation" means the direct places only.
#
# For each league and each season 2022/23-2025/26:
#   1. Freeze the world on 23 December of that season: only matches played
#      before that date count, both for the ratings and for the table.
#   2. Fit the xG model as of that date and run the season sim (10,000 runs),
#      once with rating uncertainty and once with fixed ratings.
#   3. Compare P(title), P(top 4) and P(relegation) with what happened.
#
# The final table is the official one as far as points go: results plus
# every points deduction in data/point_deductions.csv, ranked by points,
# then goal difference, then goals scored. A play-off between teams level on
# points (Serie A 2022/23's Spezia v Verona) is decided by its result.
# Head-to-head tiebreaks are not applied.
# The sim's starting table on 23 December includes only the deductions
# applied before that date (e.g. Everton's -10 on 17 Nov 2023, but not
# Juventus's, which came in January-May 2023): what was known at the time.
# The sim never predicts future deductions.
#
# Scores
#   Brier = mean over teams of (p - outcome)^2, per outcome type.
#   Baseline = always predicting that league-season's base rate (1/n title,
#   4/n top 4, relegated/n relegation); Brier skill = 1 - Brier / baseline.
#   Calibration table: all three outcome types pooled, binned by predicted
#   probability, predicted vs observed event counts.
#
# Outputs: output/sim_backtest/team_probs.csv, brier.csv, calibration.csv

source("R/update_season_sim.R")
suppressPackageStartupMessages(library(purrr))

cutoff_date <- function(season) as.Date(paste0(substr(season, 1, 4), "-12-23"))

# Final table for one season: results plus all points deductions.
# Also returns on_pitch_position (results only) for comparison.
final_positions <- function(matches, season, league) {
  sm <- filter(matches, .data$season == !!season, is_played)
  league_m <- filter(sm, is_league_match)
  extra <- filter(sm, !is_league_match)
  playoff_winners <- c(
    extra$home_team[extra$home_goals > extra$away_goals],
    extra$away_team[extra$away_goals > extra$home_goals]
  )
  deductions <- deductions_as_of(league, season)
  bind_rows(
    league_m |> transmute(team = home_team, gf = home_goals, ga = away_goals),
    league_m |> transmute(team = away_team, gf = away_goals, ga = home_goals)
  ) |>
    mutate(pts = case_when(gf > ga ~ 3, gf == ga ~ 1, TRUE ~ 0)) |>
    group_by(team) |>
    summarise(on_pitch_points = sum(pts), gd = sum(gf - ga), gf = sum(gf), .groups = "drop") |>
    left_join(deductions, by = "team") |>
    mutate(
      points_deducted = coalesce(points_change, 0),
      points = on_pitch_points + points_deducted,
      won_playoff = team %in% playoff_winners
    ) |>
    arrange(desc(on_pitch_points), desc(won_playoff), desc(gd), desc(gf)) |>
    mutate(on_pitch_position = row_number()) |>
    # Play-off result only separates teams level on points, so it sits
    # between points and goal difference in the sort.
    arrange(desc(points), desc(won_playoff), desc(gd), desc(gf)) |>
    mutate(final_position = row_number())
}

backtest_one <- function(lg, data, season, sims = n_sims) {
  info <- league_info(lg)
  fmt <- league_format(lg, season)
  ref <- cutoff_date(season)
  frame <- match_frame(data$matches, data$team_match_stats)
  fit <- fit_ratings(frame, "xg", ref_date = ref, compute_cov = TRUE)
  # Pretend it's 23 December: anything played on or after that is unplayed.
  season_matches <- data$matches |>
    filter(.data$season == !!season, is_league_match) |>
    mutate(is_played = is_played & date < ref)
  check_deduction_teams(lg, data$matches)
  # Only deductions already applied before the cutoff were known then.
  known <- deductions_as_of(lg, season, as_of = ref)
  with_unc <- simulate_season(fit, season_matches, lg, sims = sims, uncertainty = TRUE, deductions = known)
  fixed <- simulate_season(fit, season_matches, lg, sims = sims, uncertainty = FALSE, deductions = known)
  final <- final_positions(data$matches, season, lg)
  n_teams <- nrow(final)
  if (n_teams != fmt$n_teams) {
    stop(sprintf("%s %s: final table has %d teams, league_formats.csv says %d", lg, season, n_teams, fmt$n_teams))
  }

  bind_rows(
    with_unc |> mutate(mode = "with rating uncertainty"),
    fixed |> mutate(mode = "fixed ratings")
  ) |>
    select(mode, team, played, points_now,
      points_deducted_known = points_deducted, avg_points,
      p_title, p_top4, p_relegation, p_relegation_playoff
    ) |>
    left_join(select(final, team,
      final_points = points, final_points_deducted = points_deducted,
      final_position, on_pitch_position
    ), by = "team") |>
    mutate(
      league = info$pitchapi_name, season = season_label(season), cutoff = ref,
      n_teams = fmt$n_teams, n_relegated_direct = fmt$n_relegated_direct, .before = 1,
      won_title = final_position == 1,
      made_top4 = final_position <= 4,
      # Direct relegation only. The play-off place is recorded separately;
      # whether that team then went down depends on a play-off we don't model.
      relegated = final_position > n_teams - fmt$n_relegated_direct,
      in_playoff_place = if (is.na(fmt$relegation_playoff_position)) NA else final_position == fmt$relegation_playoff_position
    )
}

# Long format: one row per team x outcome type, with that league-season's
# base rate (1/n for the title, 4/n for the top 4, relegated/n for
# relegation) for the baseline Brier score.
to_long <- function(probs) {
  bind_rows(
    probs |> transmute(league, season, mode, team,
      outcome = "Title", p = p_title, y = as.integer(won_title), base = 1 / n_teams
    ),
    probs |> transmute(league, season, mode, team,
      outcome = "Top 4", p = p_top4, y = as.integer(made_top4), base = 4 / n_teams
    ),
    probs |> transmute(league, season, mode, team,
      outcome = "Relegation", p = p_relegation, y = as.integer(relegated), base = n_relegated_direct / n_teams
    )
  )
}

brier_table <- function(long) {
  long |>
    group_by(mode, outcome) |>
    summarise(
      n_team_seasons = n(), events = sum(y), expected_events = sum(p),
      brier = mean((p - y)^2), baseline_brier = mean((base - y)^2), .groups = "drop"
    ) |>
    mutate(brier_skill = 1 - brier / baseline_brier)
}

calibration_table <- function(long) {
  breaks <- c(-Inf, 0.01, 0.10, 0.30, 0.70, 0.90, 0.99, Inf)
  labels <- c("<1%", "1-10%", "10-30%", "30-70%", "70-90%", "90-99%", ">=99%")
  long |>
    mutate(bin = cut(p, breaks, labels, right = FALSE)) |>
    group_by(mode, bin) |>
    summarise(
      n = n(), mean_predicted = mean(p), observed_rate = mean(y),
      expected_events = sum(p), observed_events = sum(y), .groups = "drop"
    )
}

run_sim_backtest <- function(lgs) {
  out <- ensure_dir(file.path("output", "sim_backtest"))
  # Load everything first so the database isn't held open during the sims.
  all_data <- set_names(map(lgs, load_model_data), lgs)
  probs <- map_dfr(lgs, function(lg) {
    map_dfr(backtest_seasons, function(s) {
      message(sprintf("%s %s ...", lg, s))
      backtest_one(lg, all_data[[lg]], s)
    })
  })
  write_csv(probs, file.path(out, "team_probs.csv"))
  long <- to_long(probs)
  brier <- brier_table(long)
  cal <- calibration_table(long)
  write_csv(brier, file.path(out, "brier.csv"))
  write_csv(cal, file.path(out, "calibration.csv"))
  options(width = 200)
  print(brier, width = Inf)
  print(cal, n = Inf, width = Inf)
  # The biggest surprises: outcomes that happened despite low probability.
  print(long |> filter(mode == "with rating uncertainty", y == 1, p < 0.10) |> arrange(p), n = Inf)
  invisible(list(probs = probs, brier = brier, calibration = cal))
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_sim_backtest(if (length(args) > 0) args else leagues$league)
}
