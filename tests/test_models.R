# Unit tests for the model maths. Run from the project root:
#   Rscript tests/test_models.R
# (Run as a plain script so the R/ paths resolve from the project root;
# test_that() stops with an error on the first failing expectation.)

library(testthat)
source("R/config.R")
source("R/models.R")
source("R/snapshot.R") # for no_vig(); the download code only runs via Rscript

test_that("score matrix is a probability distribution", {
  m <- score_matrix(1.6, 1.1, rho = -0.08)
  expect_equal(sum(m), 1)
  expect_true(all(m >= 0))
  expect_equal(sum(outcome_probs(m)), 1)
})

test_that("rho = 0 gives independent Poisson", {
  m <- score_matrix(1.4, 0.9, rho = 0)
  expect_equal(m[1, 1], dpois(0, 1.4) * dpois(0, 0.9) / sum(outer(dpois(0:10, 1.4), dpois(0:10, 0.9))))
  expect_equal(dc_tau(0, 0, 1.4, 0.9, 0), 1)
})

test_that("negative rho raises 0-0 and 1-1 and lowers 1-0", {
  base <- score_matrix(1.4, 1.1, rho = 0)
  dc <- score_matrix(1.4, 1.1, rho = -0.1)
  expect_gt(dc[1, 1], base[1, 1])
  expect_gt(dc[2, 2], base[2, 2])
  expect_lt(dc[2, 1], base[2, 1])
})

test_that("expected points add up to 2 or 3 per match", {
  pts <- expected_points(score_matrix(1.5, 1.2, rho = -0.05))
  p <- outcome_probs(score_matrix(1.5, 1.2, rho = -0.05))
  expect_equal(sum(pts), 3 - p[["p_draw"]])
})

test_that("no_vig removes the margin", {
  p <- no_vig(2.0, 3.4, 4.0)
  expect_equal(sum(p), 1)
  expect_true(p[1] > p[3])
})

test_that("fit_ratings recovers simulated team strengths", {
  set.seed(1)
  n_teams <- 10
  att <- seq(-0.4, 0.4, length.out = n_teams)
  def <- rev(att) * 0.5
  fixtures <- expand.grid(h = 1:n_teams, a = 1:n_teams)
  fixtures <- fixtures[fixtures$h != fixtures$a, ]
  fixtures <- fixtures[rep(seq_len(nrow(fixtures)), 3), ] # each pairing 3x
  lambda <- exp(0.25 + 0.3 + att[fixtures$h] - def[fixtures$a])
  gamma <- exp(0.25 + att[fixtures$a] - def[fixtures$h])
  train <- data.frame(
    date = as.Date("2025-01-01") + sample(0:300, nrow(fixtures), replace = TRUE),
    home_team_id = sprintf("t%02d", fixtures$h), away_team_id = sprintf("t%02d", fixtures$a),
    home_goals = rpois(nrow(fixtures), lambda), away_goals = rpois(nrow(fixtures), gamma)
  )
  train$home_xg <- train$home_goals
  train$away_xg <- train$away_goals
  fit <- fit_ratings(train, "goals", ref_date = as.Date("2025-11-01"), xi = 0)
  expect_gt(cor(fit$ratings$attack, att), 0.9)
  expect_gt(cor(fit$ratings$defence, def), 0.7)
  expect_equal(fit$home, 0.3, tolerance = 0.1)
})

test_that("season-sim scoreline sampler matches the exact scoreline matrix", {
  source("R/update_season_sim.R")
  set.seed(7)
  s <- draw_scorelines(rep(1.5, 50000), rep(1.1, 50000), rho = -0.05)
  m <- score_matrix(1.5, 1.1, rho = -0.05)
  # rows of m are home goals, columns away goals
  expect_equal(mean(s$home == 0 & s$away == 0), m[1, 1], tolerance = 0.005)
  expect_equal(mean(s$home == 1 & s$away == 0), m[2, 1], tolerance = 0.005)
  expect_equal(mean(s$home == 0 & s$away == 1), m[1, 2], tolerance = 0.005)
  expect_equal(mean(s$home > s$away), outcome_probs(m)[["p_home"]], tolerance = 0.01)
})

test_that("blocked shots are not counted as on target", {
  shot <- function(id, on, blocked = NULL) {
    s <- list(id = id, team_id = "t", player = list(id = "p", name = "P"), minute = 1L, x = 90, y = 34, event_type = "AttemptSaved", is_on_target = on)
    s$is_blocked <- blocked # NULL leaves the field out, as the feed does
    s
  }
  shots <- list(shot("saved", TRUE), shot("blocked", TRUE, TRUE), shot("wide", FALSE))
  file <- tempfile(fileext = ".json")
  write(jsonlite::toJSON(list(data = list(periods = list(list(period = "FirstHalf", shots = shots)))), auto_unbox = TRUE), file)
  expect_equal(parse_shots_file(file, "m")$is_on_target, c(TRUE, FALSE, FALSE))
})
