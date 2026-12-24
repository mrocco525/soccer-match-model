# Walk-forward test of both models against the closing market, 2022/23-2025/26.
#
# Usage: Rscript R/backtest.R laliga
#
# "Matchweek" here means a 7-day block starting on a Tuesday. LaLiga rounds
# run Friday-Monday, so each block holds one weekend round plus any midweek
# games before it. (The match list has no round number, and rescheduled games
# keep their original round anyway, so calendar blocks are the honest way to
# guarantee we only use matches played before the prediction is made.)
#
# For every block: refit both models on matches played before the block's
# Tuesday, then predict every match in the block. Nothing from the block or
# later is ever used for its own prediction.
#
# Sources scored: Goals model, xG model (raw), xG model (recalibrated, the
# headline xG numbers; see the recalibration section) and the closing market.
#
# Outputs (output/<league>/): backtest_predictions.csv, backtest_metrics.csv,
# backtest_regression.csv, xg_temperatures.csv. Charts:
# docs/calibration_<league>.png and docs/log_loss_<league>.png.

source("R/config.R")
source("R/data_store.R")
source("R/models.R")
source("R/chart_theme.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
  library(purrr)
})

# Tuesday on or before a date. POSIXlt$wday is 0 = Sunday ... 2 = Tuesday.
tuesday_on_or_before <- function(d) d - ((as.POSIXlt(d)$wday - 2) %% 7)

# ---- Walk-forward predictions ---------------------------------------------------

run_walk_forward <- function(frame) {
  test <- frame |>
    filter(season %in% backtest_seasons) |>
    mutate(block_start = tuesday_on_or_before(date))
  blocks <- sort(unique(test$block_start))

  map_dfr(seq_along(blocks), function(i) {
    start <- blocks[i]
    to_predict <- filter(test, block_start == start)
    # Training data: everything played before the block starts.
    train <- filter(frame, date < start)
    fits <- list(
      "Goals model" = fit_ratings(train, "goals", ref_date = start),
      "xG model" = fit_ratings(train, "xg", ref_date = start)
    )
    if (i %% 20 == 0) message(sprintf("  block %d/%d (%s)", i, length(blocks), start))
    imap_dfr(fits, function(fit, model_name) {
      bind_cols(
        to_predict |> select(season, block_start, match_id, date, home_team, away_team, home_goals, away_goals),
        predict_matches(fit, to_predict$home_team_id, to_predict$away_team_id)
      ) |> mutate(source = model_name, rho = fit$rho, home_adv = fit$home)
    })
  })
}

# ---- Sharpness recalibration of the xG model (temperature scaling) -------------
#
# The xG model's probabilities are flatter than the market's. Raise each to a
# power T and renormalise:
#
#   p'_k = p_k^T / (p_home^T + p_draw^T + p_away^T)
#
# T = 1 changes nothing; T > 1 makes favourites more favoured (sharper).
# Walk-forward, no peeking: the T used for season S is fitted only on
# xG-model predictions from seasons before S. For the first test season
# (2022/23) that means 2021/22, so we also make walk-forward xG predictions
# for 2021/22 from mid-October on (once each team has a few matches). These
# recalibrated probabilities are the project's headline xG-model numbers;
# the raw "xG model" is kept alongside for comparison.

calibration_start_2122 <- as.Date("2021-10-12") # a Tuesday, ~8 rounds in

apply_temperature <- function(p_home, p_draw, p_away, t) {
  m <- cbind(p_home, p_draw, p_away)^t
  m / rowSums(m)
}

# Log loss of temperature-scaled predictions; used to fit T.
temperature_log_loss <- function(t, preds) {
  p <- apply_temperature(preds$p_home, preds$p_draw, preds$p_away, t)
  col <- case_when(
    preds$home_goals > preds$away_goals ~ 1L,
    preds$home_goals == preds$away_goals ~ 2L, TRUE ~ 3L
  )
  -mean(log(p[cbind(seq_len(nrow(p)), col)]))
}

fit_temperature <- function(preds) {
  optimize(temperature_log_loss, interval = c(0.5, 3), preds = preds)$minimum
}

# Walk-forward xG-model predictions for 2021/22 (calibration data only).
predictions_2122 <- function(frame) {
  test <- frame |>
    filter(season == "2021/2022") |>
    mutate(block_start = tuesday_on_or_before(date)) |>
    filter(block_start >= calibration_start_2122)
  map_dfr(sort(unique(test$block_start)), function(start) {
    to_predict <- filter(test, block_start == start)
    fit <- fit_ratings(filter(frame, date < start), "xg", ref_date = start)
    bind_cols(
      to_predict |> select(season, block_start, match_id, date, home_team, away_team, home_goals, away_goals),
      predict_matches(fit, to_predict$home_team_id, to_predict$away_team_id)
    ) |> mutate(source = "xG model")
  })
}

# Returns the recalibrated predictions for the test seasons and the
# temperatures: one per test season (fitted on all earlier seasons), plus one
# for the current season fitted on every finished season, for live use.
recalibrate_xg <- function(frame, model_preds) {
  xg_test <- filter(model_preds, source == "xG model")
  xg_all <- bind_rows(predictions_2122(frame), xg_test)
  temps <- map_dfr(c(backtest_seasons, current_season), function(s) {
    calib <- filter(xg_all, season < s)
    tibble(season = s, temperature = fit_temperature(calib), calibration_matches = nrow(calib))
  })
  recal <- xg_test |> left_join(temps, by = "season")
  p <- apply_temperature(recal$p_home, recal$p_draw, recal$p_away, recal$temperature)
  recal <- recal |>
    mutate(p_home = p[, 1], p_draw = p[, 2], p_away = p[, 3], source = "xG model (recalibrated)") |>
    select(-temperature, -calibration_matches)
  list(preds = recal, temperatures = temps)
}

# Put market probabilities in the same long format as the model predictions.
market_rows <- function(frame, odds) {
  frame |>
    filter(season %in% backtest_seasons) |>
    mutate(block_start = tuesday_on_or_before(date)) |>
    inner_join(odds, by = "match_id") |>
    filter(!is.na(market_p_home)) |>
    transmute(season, block_start, match_id, date, home_team, away_team, home_goals, away_goals,
      p_home = market_p_home, p_draw = market_p_draw, p_away = market_p_away,
      source = "Market (closing)", market_source
    )
}

# ---- Scoring -------------------------------------------------------------------

# Long format: one row per match x outcome (home/draw/away), with the
# predicted probability and y = 1 for the outcome that happened.
to_outcomes <- function(preds) {
  preds |>
    mutate(result = case_when(
      home_goals > away_goals ~ "home",
      home_goals == away_goals ~ "draw", TRUE ~ "away"
    )) |>
    pivot_longer(c(p_home, p_draw, p_away),
      names_to = "outcome", values_to = "p",
      names_prefix = "p_"
    ) |>
    mutate(y = as.integer(outcome == result))
}

# Log loss = average of -log(probability given to what actually happened).
#   Lower is better; always guessing 1/3 each scores log(3) = 1.099.
# Brier = average over matches of the squared error summed over the three
#   outcomes. Lower is better; 1/3 each scores 0.667.
score_predictions <- function(outcomes) {
  outcomes |>
    group_by(source, match_id, season) |>
    summarise(log_loss = -log(sum(p * y)), brier = sum((p - y)^2), .groups = "drop")
}

summarise_scores <- function(match_scores) {
  by_season <- match_scores |>
    group_by(source, season = season_label(season)) |>
    summarise(n_matches = n(), log_loss = mean(log_loss), brier = mean(brier), .groups = "drop")
  overall <- match_scores |>
    group_by(source) |>
    summarise(season = "All", n_matches = n(), log_loss = mean(log_loss), brier = mean(brier), .groups = "drop")
  bind_rows(by_season, overall)
}

# ---- Does the model add anything the market doesn't know? ----------------------
#
# Logistic regression on the long (match x outcome) data:
#   y ~ logit(p_market) + logit(p_model)
# If the market already contains everything the model knows, the model's
# coefficient should be about 0 and the market's about 1. A clearly positive
# model coefficient would mean the model carries extra information.
#
# The three outcome rows of a match aren't independent, and matches in the
# same week share news, so ordinary glm standard errors are too small. We
# bootstrap instead: resample whole matchweek blocks with replacement, refit,
# and take the 2.5% and 97.5% quantiles of each coefficient.

regression_vs_market <- function(outcomes, model_name, n_boot = 1000, seed = 2026) {
  wide <- outcomes |>
    filter(source %in% c(model_name, "Market (closing)")) |>
    select(block_start, match_id, outcome, y, source, p) |>
    pivot_wider(names_from = source, values_from = p) |>
    rename(p_model = all_of(model_name), p_market = `Market (closing)`) |>
    filter(!is.na(p_model), !is.na(p_market)) |>
    mutate(logit_market = qlogis(p_market), logit_model = qlogis(p_model))

  fit_coefs <- function(d) coef(glm(y ~ logit_market + logit_model, family = binomial, data = d))
  point <- fit_coefs(wide)

  set.seed(seed)
  blocks <- unique(wide$block_start)
  rows_by_block <- split(seq_len(nrow(wide)), wide$block_start)
  boot <- t(replicate(n_boot, {
    picked <- sample(as.character(blocks), length(blocks), replace = TRUE)
    fit_coefs(wide[unlist(rows_by_block[picked], use.names = FALSE), ])
  }))

  tibble(
    model = model_name,
    term = names(point),
    estimate = unname(point),
    ci_low = apply(boot, 2, quantile, 0.025),
    ci_high = apply(boot, 2, quantile, 0.975),
    n_matches = n_distinct(wide$match_id),
    n_blocks = length(blocks),
    n_boot = n_boot
  )
}

# ---- Charts ----------------------------------------------------------------------

# Calibration: bin predictions into 10 equal-count groups per source, then
# compare the average predicted probability with how often it happened. A
# calibrated forecaster sits on the dashed diagonal. Error bars are 95%
# binomial intervals for the observed rate.
plot_calibration <- function(outcomes, league) {
  cal <- outcomes |>
    group_by(source) |>
    mutate(bin = ntile(p, 10)) |>
    group_by(source, bin) |>
    summarise(pred = mean(p), obs = mean(y), n = n(), .groups = "drop") |>
    mutate(
      se = sqrt(obs * (1 - obs) / n), lo = pmax(0, obs - 1.96 * se), hi = pmin(1, obs + 1.96 * se),
      source = factor(source, levels = names(source_colours))
    )

  p <- ggplot(cal, aes(pred, obs, colour = source)) +
    geom_abline(slope = 1, intercept = 0, linetype = "dashed", colour = ink_secondary, linewidth = 0.4) +
    geom_errorbar(aes(ymin = lo, ymax = hi), width = 0, linewidth = 0.5) +
    geom_line(linewidth = 0.7) +
    geom_point(size = 2.2) +
    facet_wrap(~source) +
    scale_colour_manual(values = source_colours, guide = "none") +
    coord_equal(xlim = c(0, 0.85), ylim = c(0, 0.85)) +
    labs(
      title = "Calibration: predicted vs observed outcome rates",
      subtitle = sprintf(
        "%s %s-%s, home/draw/away probabilities pooled, 10 equal-size bins",
        league_info(league)$pitchapi_name, season_label(backtest_seasons[1]), season_label(tail(backtest_seasons, 1))
      ),
      x = "Mean predicted probability", y = "Observed frequency",
      caption = "Dashed line = perfect calibration. Bars = 95% binomial interval."
    ) +
    theme_model()
  save_chart(p, file.path("docs", sprintf("calibration_%s.png", league)), width = 12, height = 4.2)
}

plot_log_loss <- function(metrics, league) {
  d <- metrics |>
    mutate(
      source = factor(source, levels = names(source_colours)),
      season = factor(season, levels = c(sapply(backtest_seasons, season_label), "All"))
    )
  p <- ggplot(d, aes(season, log_loss, colour = source)) +
    geom_point(size = 3, position = position_dodge(width = 0.5)) +
    scale_colour_manual(values = source_colours) +
    labs(
      title = "Walk-forward log loss by season (lower is better)",
      subtitle = sprintf(
        "%s, same matches for every source. Uniform 1/3 guess = 1.099",
        league_info(league)$pitchapi_name
      ),
      x = NULL, y = "Mean log loss per match"
    ) +
    theme_model()
  save_chart(p, file.path("docs", sprintf("log_loss_%s.png", league)), width = 8, height = 4.5)
}

# ---- Main ------------------------------------------------------------------------

run_backtest <- function(league) {
  out_dir <- ensure_dir(output_dir(league))
  data <- load_model_data(league)
  frame <- match_frame(data$matches, data$team_match_stats)

  message("Walk-forward fits...")
  model_preds <- run_walk_forward(frame)
  market_preds <- market_rows(frame, data$odds)

  message("Recalibrating the xG model (temperature fitted on earlier seasons only)...")
  recal <- recalibrate_xg(frame, model_preds)
  temps <- recal$temperatures |> mutate(league = league, .before = 1)
  write_csv(temps, file.path(out_dir, "xg_temperatures.csv"))
  print(temps)

  # Score every source on exactly the same matches: those the market priced
  # (every played match in these seasons, per the data checks).
  common_ids <- intersect(model_preds$match_id, market_preds$match_id)
  preds <- bind_rows(model_preds, recal$preds, market_preds) |> filter(match_id %in% common_ids)
  write_csv(preds, file.path(out_dir, "backtest_predictions.csv"))

  outcomes <- to_outcomes(preds)
  metrics <- summarise_scores(score_predictions(outcomes))
  write_csv(metrics, file.path(out_dir, "backtest_metrics.csv"))
  message("\nLog loss / Brier:")
  print(metrics |> select(season, source, n_matches, log_loss, brier) |> arrange(season, source), n = Inf)

  message("\nRegression y ~ logit(market) + logit(model), block bootstrap...")
  reg <- bind_rows(
    regression_vs_market(outcomes, "Goals model"),
    regression_vs_market(outcomes, "xG model"),
    regression_vs_market(outcomes, "xG model (recalibrated)")
  )
  write_csv(reg, file.path(out_dir, "backtest_regression.csv"))
  print(reg)

  plot_calibration(outcomes, league)
  plot_log_loss(metrics, league)
  invisible(list(preds = preds, metrics = metrics, regression = reg))
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_backtest(if (length(args) >= 1) args[1] else "laliga")
}
