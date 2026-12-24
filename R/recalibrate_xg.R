# Report on the xG model's sharpness recalibration, raw vs recalibrated.
#
# Usage: Rscript R/recalibrate_xg.R [league ...]   (default: all five leagues)
# (after R/backtest.R has run for each league)
#
# The recalibration itself (temperature scaling, fitted walk-forward on
# earlier seasons only) lives in R/backtest.R, which scores the recalibrated
# xG model as its own source. This script only collects the results: log
# loss, Brier and the market-regression coefficient before and after, with
# the temperature used in each test season.
#
# Outputs: output/<league>/xg_recalibration_by_season.csv,
#          output/xg_recalibration_summary.csv

source("R/config.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
  library(purrr)
})

xg_sources <- c("xG model", "xG model (recalibrated)", "Market (closing)")

recalibration_report <- function(lg) {
  dir <- output_dir(lg)
  metrics <- read_csv(file.path(dir, "backtest_metrics.csv"), show_col_types = FALSE) |>
    filter(source %in% xg_sources)
  reg <- read_csv(file.path(dir, "backtest_regression.csv"), show_col_types = FALSE) |>
    filter(term == "logit_model", model %in% xg_sources)
  temps <- read_csv(file.path(dir, "xg_temperatures.csv"), show_col_types = FALSE) |>
    mutate(season = season_label(season))
  if (!"xG model (recalibrated)" %in% metrics$source) {
    stop("No recalibrated xG model in ", lg, "'s backtest output; rerun R/backtest.R ", lg)
  }

  by_season <- temps |>
    select(season, temperature, calibration_matches) |>
    left_join(
      metrics |> filter(season != "All") |> select(season, source, log_loss, brier) |>
        pivot_wider(names_from = source, values_from = c(log_loss, brier)),
      by = "season"
    )
  write_csv(by_season, file.path(dir, "xg_recalibration_by_season.csv"))

  test_temps <- filter(temps, season %in% season_label(backtest_seasons))
  metrics |>
    filter(season == "All") |>
    select(source, log_loss, brier, n_matches) |>
    left_join(reg |> select(source = model, coef_model = estimate, coef_ci_low = ci_low, coef_ci_high = ci_high), by = "source") |>
    mutate(
      league = league_info(lg)$pitchapi_name, .before = 1,
      temperatures = paste(sprintf("%.2f", test_temps$temperature), collapse = " / "),
      live_temperature = temps$temperature[temps$season == season_label(current_season)]
    )
}

run_recalibration_report <- function(lgs) {
  summary <- map_dfr(lgs, recalibration_report)
  write_csv(summary, file.path("output", "xg_recalibration_summary.csv"))
  options(width = 200)
  print(summary |> mutate(across(where(is.double), \(v) round(v, 4))), n = Inf, width = Inf)
  invisible(summary)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_recalibration_report(if (length(args) > 0) args else leagues$league)
}
