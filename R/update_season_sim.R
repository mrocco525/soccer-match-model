# Season simulation: 10,000 Monte Carlo runs of the remaining fixtures.
#
# Usage (weekly, after refreshing the data):
#   Rscript R/snapshot.R laliga
#   Rscript R/data_store.R laliga
#   Rscript R/update_season_sim.R laliga
#
# Method
#   1. Fit the xG model on every match played so far (ratings as of today),
#      including the covariance of the ratings (see fit_ratings()).
#   2. Each simulated season first draws its own set of ratings from that
#      covariance (a multivariate normal around the fitted values). This is
#      the "parameter uncertainty" step: we don't know Barcelona's true
#      strength exactly, so each run uses a plausible version of it.
#   3. With those ratings, every unplayed fixture gets a scoreline drawn from
#      its Dixon-Coles scoreline matrix.
#   4. Points, goal difference and goals are added to the current table, and
#      each simulated season is ranked.
# The script also runs a "fixed ratings" version (step 2 skipped, every run
# uses the point estimates) so the two can be compared. Fixed ratings ignore
# that the ratings are estimates and so give overconfident odds.
#
# Points deductions already in force (data/point_deductions.csv) are added
# to the starting table; future deductions are not predicted.
#
# Tiebreaks: points, then goal difference, then goals scored, then random.
# The real rules use head-to-head first in LaLiga, Serie A and (partly) the
# others; that is ignored here (limitation).
#
# Output: output/<league>/season_sim/season_sim_<league>_<date>.csv (headline
# columns use parameter uncertainty; *_fixed columns are the fixed version)
# and docs/season_sim_<league>.png

source("R/config.R")
source("R/data_store.R")
source("R/models.R")
source("R/chart_theme.R")
source("R/deductions.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
})

n_sims <- 10000

# ---- Rating draws ----------------------------------------------------------------

# Returns a list of per-simulation parameters: mu and home (vectors of length
# sims) and att/def (matrices: sims x teams). With uncertainty = FALSE every
# row is just the point estimate.
draw_ratings <- function(fit, sims, uncertainty) {
  n <- nrow(fit$ratings)
  draws <- if (uncertainty) {
    MASS::mvrnorm(sims, mu = fit$par, Sigma = fit$cov)
  } else {
    matrix(fit$par, sims, length(fit$par), byrow = TRUE)
  }
  list(
    mu = draws[, 1], home = draws[, 2],
    att = draws[, 3:(n + 2), drop = FALSE],
    def = draws[, (n + 3):(2 * n + 2), drop = FALSE]
  )
}

# Attack/defence columns for one team across all simulations. A team the fit
# hasn't seen gets the average of the three weakest teams (as in models.R).
team_cols <- function(fit, draws, team_id) {
  j <- match(team_id, fit$ratings$team_id)
  if (is.na(j)) {
    r <- fit$ratings
    weakest <- order(r$attack + r$defence)[1:3]
    return(list(att = rowMeans(draws$att[, weakest]), def = rowMeans(draws$def[, weakest])))
  }
  list(att = draws$att[, j], def = draws$def[, j])
}

# ---- Scoreline draws -----------------------------------------------------------

# Draw one scoreline per simulation when every simulation has its own rates
# (lambda, gamma are vectors of length sims). Builds all the scoreline
# matrices at once as a sims x 121 table: column k holds scoreline
# (home = (k-1) %% 11, away = (k-1) %/% 11). Then applies the Dixon-Coles
# tau to the four low scores, normalises each row, and samples a column per
# row by comparing one uniform draw with the row's cumulative probabilities.
draw_scorelines <- function(lambda, gamma, rho, goals = max_goals) {
  g <- 0:goals
  # sims x 11 matrices: entry [s, g+1] = P(side scores g | its rate in sim s).
  # dpois takes (count, rate), so the arguments are swapped inside.
  ph <- outer(lambda, g, \(rate, count) dpois(count, rate))
  pa <- outer(gamma, g, \(rate, count) dpois(count, rate))
  n_g <- goals + 1
  home_of_col <- rep(seq_len(n_g), times = n_g)
  away_of_col <- rep(seq_len(n_g), each = n_g)
  p <- ph[, home_of_col] * pa[, away_of_col]
  p[, 1] <- p[, 1] * (1 - lambda * gamma * rho) # 0-0
  p[, 2] <- p[, 2] * (1 + gamma * rho) # 1-0
  p[, n_g + 1] <- p[, n_g + 1] * (1 + lambda * rho) # 0-1
  p[, n_g + 2] <- p[, n_g + 2] * (1 - rho) # 1-1
  p <- p / rowSums(p)
  # Inverse-CDF sampling: walk across the columns keeping a running total of
  # probability per row; the drawn column k is 1 + the number of columns whose
  # running total is still below that row's uniform draw u. (Never looks past
  # the last column, so rounding can't push k out of range.)
  u <- runif(length(lambda))
  k <- rep(1L, length(lambda))
  running <- p[, 1]
  for (j in 2:ncol(p)) {
    k <- k + (running < u)
    running <- running + p[, j]
  }
  list(home = home_of_col[k] - 1, away = away_of_col[k] - 1)
}

# ---- One full simulation -------------------------------------------------------

# deductions: tibble(team, points_change) of points changes already in force
# (see R/deductions.R); they are added to the starting table.
# Cut-offs come from data/league_formats.csv for that season:
#   p_relegation          = finishing in the direct relegation places
#   p_relegation_playoff  = finishing in the play-off place (NA if none);
#                           the play-off itself (against a second-tier side)
#                           is not simulated.
simulate_season <- function(fit, season_matches, league, sims = n_sims, uncertainty = TRUE, seed = 2026,
                            deductions = tibble(team = character(), points_change = numeric())) {
  season <- unique(season_matches$season)
  if (length(season) != 1) stop("season_matches must hold exactly one season")
  fmt <- league_format(league, season)
  played <- filter(season_matches, is_played)
  remaining <- filter(season_matches, !is_played, !status %in% c("cancelled", "canceled"))
  teams <- sort(unique(c(season_matches$home_team, season_matches$away_team)))
  team_ids <- season_matches$home_team_id[match(teams, season_matches$home_team)]
  n_teams <- length(teams)
  if (n_teams != fmt$n_teams) {
    stop(sprintf("%s %s: %d teams in the fixtures but %d in league_formats.csv", league, season, n_teams, fmt$n_teams))
  }

  current <- bind_rows(
    played |> transmute(team = home_team, gf = home_goals, ga = away_goals),
    played |> transmute(team = away_team, gf = away_goals, ga = home_goals)
  ) |>
    mutate(pts = case_when(gf > ga ~ 3, gf == ga ~ 1, TRUE ~ 0)) |>
    group_by(team) |>
    summarise(played = n(), points = sum(pts), gd = sum(gf - ga), gf = sum(gf), .groups = "drop") |>
    right_join(tibble(team = teams), by = "team") |>
    mutate(across(c(played, points, gd, gf), \(v) coalesce(v, 0))) |>
    left_join(deductions, by = "team") |>
    mutate(points_deducted = coalesce(points_change, 0), points = points + points_deducted) |>
    select(-points_change) |>
    arrange(match(team, teams))

  # Matrices: one row per team, one column per simulated season.
  pts <- matrix(current$points, n_teams, sims)
  gd <- matrix(current$gd, n_teams, sims)
  gf <- matrix(current$gf, n_teams, sims)

  set.seed(seed)
  draws <- draw_ratings(fit, sims, uncertainty)
  for (i in seq_len(nrow(remaining))) {
    hc <- team_cols(fit, draws, remaining$home_team_id[i])
    ac <- team_cols(fit, draws, remaining$away_team_id[i])
    lambda <- exp(draws$mu + draws$home + hc$att - ac$def)
    gamma <- exp(draws$mu + ac$att - hc$def)
    s <- draw_scorelines(lambda, gamma, fit$rho)
    h <- match(remaining$home_team[i], teams)
    a <- match(remaining$away_team[i], teams)
    pts[h, ] <- pts[h, ] + ifelse(s$home > s$away, 3, ifelse(s$home == s$away, 1, 0))
    pts[a, ] <- pts[a, ] + ifelse(s$away > s$home, 3, ifelse(s$home == s$away, 1, 0))
    gd[h, ] <- gd[h, ] + s$home - s$away
    gd[a, ] <- gd[a, ] + s$away - s$home
    gf[h, ] <- gf[h, ] + s$home
    gf[a, ] <- gf[a, ] + s$away
  }

  # Final position in every simulated season: order() ranks by points, then
  # goal difference, then goals, then a random tiebreak.
  position <- matrix(0L, n_teams, sims)
  for (s in seq_len(sims)) {
    ranking <- order(-pts[, s], -gd[, s], -gf[, s], runif(n_teams))
    position[ranking, s] <- seq_len(n_teams)
  }

  rated <- team_ratings(fit, team_ids)
  se <- if (!is.null(fit$cov)) sqrt(diag(fit$cov)) else rep(NA_real_, length(fit$par))
  j <- match(team_ids, fit$ratings$team_id)
  n_fit <- nrow(fit$ratings)
  tibble(
    team = teams,
    played = current$played,
    points_now = current$points,
    points_deducted = current$points_deducted,
    xg_attack = rated$attack,
    xg_attack_se = se[2 + j],
    xg_defence = rated$defence,
    xg_defence_se = se[2 + n_fit + j],
    avg_points = rowMeans(pts),
    sd_points = apply(pts, 1, sd),
    avg_position = rowMeans(position),
    p_title = rowMeans(position == 1),
    p_top4 = rowMeans(position <= 4),
    p_relegation = rowMeans(position > n_teams - fmt$n_relegated_direct),
    p_relegation_playoff = if (is.na(fmt$relegation_playoff_position)) {
      NA_real_
    } else {
      rowMeans(position == fmt$relegation_playoff_position)
    },
    remaining_fixtures = nrow(remaining)
  )
}

run_both <- function(matches, team_match_stats, league, run_date = Sys.Date()) {
  frame <- match_frame(matches, team_match_stats)
  season_matches <- filter(matches, season == current_season, is_league_match)
  check_deduction_teams(league, matches)
  # Deductions in force on the run date (applied on or before it).
  deductions <- deductions_as_of(league, current_season, as_of = run_date + 1)
  fit <- fit_ratings(frame, "xg", ref_date = run_date, compute_cov = TRUE)
  with_unc <- simulate_season(fit, season_matches, league, uncertainty = TRUE, deductions = deductions)
  fixed <- simulate_season(fit, season_matches, league, uncertainty = FALSE, deductions = deductions)
  fixed_cols <- fixed |>
    select(team,
      avg_points_fixed = avg_points, sd_points_fixed = sd_points,
      p_title_fixed = p_title, p_top4_fixed = p_top4, p_relegation_fixed = p_relegation,
      p_relegation_playoff_fixed = p_relegation_playoff
    )
  with_unc |>
    left_join(fixed_cols, by = "team") |>
    mutate(run_date = run_date, n_sims = n_sims, rating_dispersion = fit$dispersion, .before = 1) |>
    arrange(desc(avg_points))
}

# ---- Chart ------------------------------------------------------------------------

plot_season_sim <- function(sim, league) {
  d <- sim |>
    select(team, Title = p_title, `Top 4` = p_top4, Relegation = p_relegation) |>
    pivot_longer(c(Title, `Top 4`, Relegation), names_to = "outcome", values_to = "p") |>
    mutate(
      team = factor(team, levels = rev(sim$team)),
      outcome = factor(outcome, levels = c("Title", "Top 4", "Relegation")),
      label = case_when(p == 0 ~ "0%", p < 0.005 ~ "<1%", p > 0.995 & p < 1 ~ ">99%", TRUE ~ sprintf("%.0f%%", 100 * p))
    )
  p <- ggplot(d, aes(p, team)) +
    geom_col(fill = "#257de0", width = 0.7) +
    geom_text(aes(label = label), hjust = -0.15, size = 2.8, colour = ink_primary) +
    facet_wrap(~outcome, nrow = 1) +
    scale_x_continuous(labels = scales::percent, limits = c(0, 1.18), breaks = c(0, 0.5, 1)) +
    labs(
      title = sprintf("%s %s season simulation", league_info(league)$pitchapi_name, season_label(current_season)),
      subtitle = sprintf(
        "%s simulations of %d remaining fixtures, xG-model ratings as of %s, with rating uncertainty.\nTeams ordered by average final points.",
        format(sim$n_sims[1], big.mark = ","), sim$remaining_fixtures[1], format(sim$run_date[1], "%d %b %Y")
      ),
      x = NULL, y = NULL
    ) +
    theme_model() +
    theme(panel.grid.major.y = element_blank())
  save_chart(p, file.path("docs", sprintf("season_sim_%s.png", league)), width = 10, height = 6)
}

run_season_sim <- function(league, run_date = Sys.Date()) {
  data <- load_model_data(league)
  sim <- run_both(data$matches, data$team_match_stats, league, run_date)
  out_dir <- ensure_dir(file.path(output_dir(league), "season_sim"))
  file <- file.path(out_dir, sprintf("season_sim_%s_%s.csv", league, run_date))
  write_csv(sim, file)
  message("Saved ", file)
  print(sim |> select(
    team, points_now, avg_points, p_title, p_title_fixed, p_top4, p_top4_fixed,
    p_relegation, p_relegation_fixed, p_relegation_playoff
  ) |>
    mutate(across(where(is.double), \(v) round(v, 3))), n = Inf, width = Inf)
  plot_season_sim(sim, league)
  invisible(sim)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  run_season_sim(if (length(args) >= 1) args[1] else "laliga")
}
