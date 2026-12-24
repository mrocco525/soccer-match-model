# Luck table: actual points vs expected points (xPts) per team per season.
#
# Usage: Rscript R/luck_table.R laliga
#
# xPts for one match: treat each side's goals as Poisson with mean equal to
# the xG it created in that match, build the scoreline matrix with the same
# score_matrix() the models use (including the xG model's low-score
# correction rho, fitted on that season), and take 3 * P(win) + 1 * P(draw).
# Summed over a season, xPts says how many points a team's chances "deserved".
#
#   points - xPts > 0  : more points than the chances suggest (finishing,
#                        goalkeeping, or luck)
#   points - xPts < 0  : fewer points than the chances suggest
#
# Also reported: goals for/against vs xG for/against.
# Output: output/<league>/luck_table.csv and docs/luck_table_<league>.png
# (current season).

source("R/config.R")
source("R/data_store.R")
source("R/models.R")
source("R/chart_theme.R")
source("R/deductions.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(purrr)
})

# Expected points for both sides of every match in a season.
season_xpts <- function(season_frame, rho) {
  pts <- t(mapply(
    \(hx, ax) expected_points(score_matrix(hx, ax, rho)),
    season_frame$home_xg, season_frame$away_xg
  ))
  bind_rows(
    tibble(
      match_id = season_frame$match_id, team = season_frame$home_team,
      goals_for = season_frame$home_goals, goals_against = season_frame$away_goals,
      xg_for = season_frame$home_xg, xg_against = season_frame$away_xg, xpts = pts[, "home"]
    ),
    tibble(
      match_id = season_frame$match_id, team = season_frame$away_team,
      goals_for = season_frame$away_goals, goals_against = season_frame$home_goals,
      xg_for = season_frame$away_xg, xg_against = season_frame$home_xg, xpts = pts[, "away"]
    )
  ) |>
    mutate(points = case_when(goals_for > goals_against ~ 3, goals_for == goals_against ~ 1, TRUE ~ 0))
}

build_luck_table <- function(frame) {
  map_dfr(seasons, function(s) {
    sf <- filter(frame, season == s, !is.na(home_xg))
    if (nrow(sf) == 0) {
      return(NULL)
    }
    # rho from an xG-model fit at the end of that season's data.
    rho <- fit_ratings(frame, "xg", ref_date = max(sf$date) + 1)$rho
    season_xpts(sf, rho) |>
      group_by(team) |>
      summarise(
        played = n(), points = sum(points), xpts = sum(xpts),
        goals_for = sum(goals_for), xg_for = sum(xg_for),
        goals_against = sum(goals_against), xg_against = sum(xg_against),
        .groups = "drop"
      ) |>
      mutate(
        season = s, .before = 1,
        points_minus_xpts = points - xpts,
        goals_minus_xg = goals_for - xg_for,
        # Positive = conceded fewer than the chances allowed (good keeper/luck).
        xg_against_minus_goals_against = xg_against - goals_against,
        rho = rho
      ) |>
      arrange(desc(points_minus_xpts))
  })
}

# Diverging bars around zero: blue = above xPts, orange = below. Team names
# and values are in text ink; the colour only marks the direction.
plot_luck <- function(luck, league, season, last_date) {
  d <- filter(luck, .data$season == !!season) |>
    mutate(
      direction = if_else(points_minus_xpts >= 0, "More points than xPts", "Fewer points than xPts"),
      team = reorder(team, points_minus_xpts)
    )
  p <- ggplot(d, aes(points_minus_xpts, team, fill = direction)) +
    geom_col(width = 0.7) +
    geom_vline(xintercept = 0, colour = ink_secondary, linewidth = 0.4) +
    geom_text(aes(
      label = sprintf("%+.1f", points_minus_xpts),
      hjust = if_else(points_minus_xpts >= 0, -0.15, 1.15)
    ), colour = ink_primary, size = 3) +
    scale_fill_manual(values = c("More points than xPts" = "#257de0", "Fewer points than xPts" = "#f47230")) +
    scale_x_continuous(expand = expansion(mult = 0.15)) +
    labs(
      title = sprintf("Points minus expected points, %s %s", league_info(league)$pitchapi_name, season_label(season)),
      subtitle = sprintf(
        "Matches played up to %s. xPts from each match's xG via the xG model's scoreline matrix.",
        format(last_date, "%d %b %Y")
      ),
      x = "Points - xPts", y = NULL
    ) +
    theme_model() +
    theme(panel.grid.major.y = element_blank())
  save_chart(p, file.path("docs", sprintf("luck_table_%s.png", league)), width = 8, height = 6)
}

run_luck_table <- function(league) {
  out_dir <- ensure_dir(output_dir(league))
  data <- load_model_data(league)
  frame <- match_frame(data$matches, data$team_match_stats)
  # Luck compares on-pitch points with xPts, so deductions are not luck and
  # are not subtracted there; they are shown alongside as official_points.
  season_deductions <- read_deductions(league) |>
    group_by(season, team) |>
    summarise(points_deducted = sum(points_change), .groups = "drop")
  luck <- build_luck_table(frame) |>
    left_join(season_deductions, by = c("season", "team")) |>
    mutate(points_deducted = coalesce(points_deducted, 0), official_points = points + points_deducted)
  write_csv(luck, file.path(out_dir, "luck_table.csv"))
  message("Current season:")
  print(filter(luck, season == current_season) |>
    select(team, played, points, xpts, points_minus_xpts, goals_for, xg_for, goals_against, xg_against) |>
    mutate(across(where(is.double), \(v) round(v, 1))), n = Inf)
  last_date <- max(frame$date[frame$season == current_season])
  plot_luck(luck, league, current_season, last_date)
  invisible(luck)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_luck_table(if (length(args) >= 1) args[1] else "laliga")
}
