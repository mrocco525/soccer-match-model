# Cross-league comparison of the walk-forward results and odds join rates.
#
# Usage: Rscript R/compare_leagues.R
# (after R/backtest.R has run for each league)
#
# Outputs
#   output/cross_league_metrics.csv     log loss / Brier per league and source
#   output/cross_league_regression.csv  market vs model coefficients per league
#   output/cross_league_join_rates.csv  odds join rates per league
#   docs/cross_league_gap.png           model log loss minus market log loss
#
# "Gap to market" = model log loss - market log loss over the same matches.
# A bigger gap means the closing line is harder for this model to match.

source("R/config.R")
source("R/chart_theme.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
  library(purrr)
})

available_leagues <- function() {
  leagues$league[file.exists(file.path(output_dir(leagues$league), "backtest_metrics.csv"))]
}

league_name <- function(lg) vapply(lg, \(x) league_info(x)$pitchapi_name, character(1))

# Models compared with the market. The recalibrated xG model is the headline;
# the raw xG and goals models are kept for comparison.
gap_models <- c("Goals model", "xG model", "xG model (recalibrated)")

# Join rate, two ways:
#   odds side:   football-data rows that found a PitchAPI match
#   PitchAPI side: played PitchAPI matches that got an odds row
join_rates <- function(lg) {
  dir <- processed_dir(lg)
  matches <- read_csv(file.path(dir, "matches.csv"), show_col_types = FALSE)
  odds <- read_csv(file.path(dir, "odds.csv"), show_col_types = FALSE)
  log <- read_csv(file.path(dir, "odds_join_log.csv"), show_col_types = FALSE, col_types = cols(.default = "c"))
  n_fd_unjoined <- sum(log$issue == "odds_row_without_pitchapi_match")
  n_played <- sum(matches$is_played)
  tibble(
    league = league_name(lg),
    fd_rows = nrow(odds) + n_fd_unjoined,
    fd_rows_joined = nrow(odds),
    fd_join_rate = nrow(odds) / (nrow(odds) + n_fd_unjoined),
    pitchapi_played = n_played,
    pitchapi_played_with_odds = sum(matches$is_played & matches$match_id %in% odds$match_id),
    pitchapi_join_rate = pitchapi_played_with_odds / n_played,
    date_mismatches = sum(log$issue == "date_mismatch_over_1_day"),
    unmapped_names = sum(log$issue == "unmapped_team_name")
  )
}

run_compare <- function() {
  lgs <- available_leagues()
  metrics <- map_dfr(lgs, \(lg) read_csv(file.path(output_dir(lg), "backtest_metrics.csv"), show_col_types = FALSE) |>
    mutate(league = league_name(lg), .before = 1))
  regression <- map_dfr(lgs, \(lg) read_csv(file.path(output_dir(lg), "backtest_regression.csv"), show_col_types = FALSE) |>
    mutate(league = league_name(lg), .before = 1))
  joins <- map_dfr(lgs, join_rates)

  write_csv(metrics, file.path("output", "cross_league_metrics.csv"))
  write_csv(regression, file.path("output", "cross_league_regression.csv"))
  write_csv(joins, file.path("output", "cross_league_join_rates.csv"))

  # Per-match log loss differences give a CI for the gap: bootstrap matchweek
  # blocks, as in backtest.R.
  gaps <- map_dfr(lgs, function(lg) {
    preds <- read_csv(file.path(output_dir(lg), "backtest_predictions.csv"), show_col_types = FALSE) |>
      mutate(
        p_actual = case_when(home_goals > away_goals ~ p_home, home_goals == away_goals ~ p_draw, TRUE ~ p_away),
        log_loss = -log(p_actual)
      ) |>
      select(block_start, match_id, source, log_loss) |>
      pivot_wider(names_from = source, values_from = log_loss)
    map_dfr(gap_models, function(model) {
      d <- preds |> transmute(block_start, gap = .data[[model]] - `Market (closing)`)
      by_block <- split(d$gap, d$block_start)
      set.seed(2026)
      boot <- replicate(1000, mean(unlist(sample(by_block, length(by_block), replace = TRUE))))
      tibble(
        league = league_name(lg), model = model, gap = mean(d$gap),
        ci_low = quantile(boot, 0.025), ci_high = quantile(boot, 0.975), n_matches = nrow(d)
      )
    })
  })
  write_csv(gaps, file.path("output", "cross_league_gap.csv"))

  # Leagues ordered by the headline (recalibrated) xG model's gap.
  order <- gaps |>
    filter(model == "xG model (recalibrated)") |>
    arrange(gap) |>
    pull(league)
  p <- ggplot(
    mutate(gaps,
      league = factor(league, levels = rev(order)),
      model = factor(model, levels = gap_models)
    ),
    aes(gap, league, colour = model)
  ) +
    geom_vline(xintercept = 0, colour = ink_secondary, linewidth = 0.4) +
    geom_errorbar(aes(xmin = ci_low, xmax = ci_high),
      orientation = "y", width = 0, linewidth = 0.6,
      position = position_dodge(width = 0.6)
    ) +
    geom_point(size = 2.6, position = position_dodge(width = 0.6)) +
    scale_colour_manual(values = source_colours[gap_models]) +
    labs(
      title = "How far each model trails the closing line",
      subtitle = sprintf(
        "Mean log loss per match, model minus market, walk-forward %s-%s.\n0 = as good as the market; right = worse. Bars: 95%% block-bootstrap interval.",
        season_label(backtest_seasons[1]), season_label(tail(backtest_seasons, 1))
      ),
      x = "Log loss gap to market", y = NULL
    ) +
    theme_model() +
    theme(panel.grid.major.y = element_blank())
  save_chart(p, file.path("docs", "cross_league_gap.png"), width = 8, height = 5)

  print(gaps, n = Inf)
  print(joins, width = Inf)
  invisible(list(metrics = metrics, regression = regression, joins = joins, gaps = gaps))
}

if (sys.nframe() == 0) run_compare()
