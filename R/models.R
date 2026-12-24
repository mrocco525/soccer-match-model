# Match models: Dixon-Coles on goals, and the same structure fit on xG.
#
# Both models give every team an attack rating and a defence rating, plus a
# league-wide home advantage:
#
#   expected home goals  lambda = exp(mu + home + attack[home] - defence[away])
#   expected away goals  gamma  = exp(mu        + attack[away] - defence[home])
#
# mu is the log of a typical team's goals per match. Ratings are on the log
# scale, so attack = 0.2 means about exp(0.2) = 22% more goals than average,
# and a higher defence rating means fewer goals conceded.
#
# Fitting is done in two steps, which keeps each step easy to explain:
#   1. Ratings: maximise a time-weighted Poisson log-likelihood. For the goals
#      model the response is goals scored; for the xG model it is xG created
#      (so the ratings measure chance quality, not finishing luck).
#   2. Low-score correction (Dixon-Coles rho): with the ratings fixed, pick the
#      rho that best fits actual scorelines. Plain Poisson gets 0-0, 1-0, 0-1
#      and 1-1 slightly wrong (real matches have more draws); rho fixes that.
# The original Dixon & Coles (1997) paper fits everything jointly; the two-step
# version gives very close ratings and lets both models share one code path.

# ---- Settings ----------------------------------------------------------------

# Time decay. A match played t days ago gets weight exp(-xi * t), so recent
# form counts more. Dixon & Coles found xi = 0.0065 per half-week works best
# for English football; converted to days that is 0.0065 / 3.5. Half-life =
# log(2) / xi, about 373 days. Fixed in advance, not tuned on the test seasons.
xi_per_day <- 0.0065 / 3.5

# Only use matches from the last two years: older ones have weight < 0.26 and
# mostly slow the fit down.
window_days <- 730

# Ridge penalty: adds ridge * (attack^2 + defence^2) for every team, which
# pulls ratings toward the league average (0) when a team has few matches,
# e.g. a promoted club in its first weeks. It also pins down the scale: without
# it you could add the same constant to every attack and defence rating and
# get identical predictions. The penalty's curvature (2 * ridge = 4) is about
# what three recent matches add to one rating (each adds roughly its expected
# goals, ~1.3), so the pull matters in the first weeks and then fades.
ridge <- 2

# Scorelines 0..10 for each side; the probability of 11+ is negligible.
max_goals <- 10

# ---- Data prep -------------------------------------------------------------------

# One row per played match with both teams' goals and xG side by side.
match_frame <- function(matches, team_match_stats) {
  xg <- team_match_stats |>
    dplyr::filter(is_home) |>
    dplyr::select(match_id, home_xg = xg, away_xg = xg_against)
  matches |>
    # League matches only: extra fixtures like play-offs are left out, and so
    # are awarded results, whose score was decided off the pitch. Awarded
    # results still count in league tables (sim and sim backtest).
    dplyr::filter(is_played, is_league_match, status != "awarded") |>
    dplyr::left_join(xg, by = "match_id") |>
    dplyr::select(
      season, match_id, date, home_team_id, home_team, away_team_id, away_team,
      home_goals, away_goals, home_xg, away_xg
    )
}

# ---- Step 1: ratings ---------------------------------------------------------

# Time-decay weights relative to the fitting date.
decay_weights <- function(dates, ref_date, xi = xi_per_day) {
  exp(-xi * as.numeric(ref_date - dates))
}

# Sum `values` by integer group `idx` into a vector of length n (groups with
# no rows get 0). Used to add up gradient pieces per team.
sum_by <- function(values, idx, n) {
  out <- numeric(n)
  s <- rowsum(values, idx)
  out[as.integer(rownames(s))] <- s[, 1]
  out
}

# Fit attack/defence/home ratings.
#   train:    match_frame rows played before ref_date
#   response: "goals" or "xg"
fit_ratings <- function(train, response = c("goals", "xg"), ref_date,
                        xi = xi_per_day, ridge_strength = ridge, compute_cov = FALSE) {
  response <- match.arg(response)
  train <- train[train$date < ref_date & train$date >= ref_date - window_days, ]
  y_home <- if (response == "goals") train$home_goals else train$home_xg
  y_away <- if (response == "goals") train$away_goals else train$away_xg
  keep <- !is.na(y_home) & !is.na(y_away)
  train <- train[keep, ]
  y_home <- y_home[keep]
  y_away <- y_away[keep]

  teams <- sort(unique(c(train$home_team_id, train$away_team_id)))
  n <- length(teams)
  h <- match(train$home_team_id, teams) # integer team index of each home side
  a <- match(train$away_team_id, teams)
  w <- decay_weights(train$date, ref_date, xi)

  # Parameter vector: mu, home, attack[1..n], defence[1..n]
  unpack <- function(par) {
    list(mu = par[1], home = par[2], att = par[3:(n + 2)], def = par[(n + 3):(2 * n + 2)])
  }

  # Negative weighted Poisson log-likelihood plus the ridge penalty.
  # For one side with rate lambda and observed y, the Poisson log-likelihood
  # is y * log(lambda) - lambda - log(y!). log(y!) doesn't depend on the
  # ratings, so we drop it; that also lets y be a non-integer xG total
  # (this is the standard "quasi-Poisson" trick for fitting rates to xG).
  # Each match contributes its weight w times the home and away terms.
  objective <- function(par) {
    p <- unpack(par)
    eta_h <- p$mu + p$home + p$att[h] - p$def[a] # log of expected home goals
    eta_a <- p$mu + p$att[a] - p$def[h] # log of expected away goals
    loglik <- sum(w * (y_home * eta_h - exp(eta_h) + y_away * eta_a - exp(eta_a)))
    -loglik + ridge_strength * sum(p$att^2 + p$def^2)
  }

  # Exact gradient, so optim doesn't have to estimate it numerically.
  # d(-loglik)/d(eta) = -w * (y - lambda) for each side; the chain rule then
  # sends that to mu, home, and the teams involved (defence enters with a minus).
  gradient <- function(par) {
    p <- unpack(par)
    eta_h <- p$mu + p$home + p$att[h] - p$def[a]
    eta_a <- p$mu + p$att[a] - p$def[h]
    g_h <- -w * (y_home - exp(eta_h))
    g_a <- -w * (y_away - exp(eta_a))
    c(
      sum(g_h) + sum(g_a), # mu
      sum(g_h), # home advantage only affects home sides
      sum_by(g_h, h, n) + sum_by(g_a, a, n) + 2 * ridge_strength * p$att,
      -(sum_by(g_h, a, n) + sum_by(g_a, h, n)) + 2 * ridge_strength * p$def
    )
  }

  start <- c(log(mean(c(y_home, y_away))), 0.25, rep(0, 2 * n))
  opt <- optim(start, objective, gradient, method = "BFGS", control = list(maxit = 500))
  if (opt$convergence != 0) warning("Rating fit did not converge (code ", opt$convergence, ")")
  p <- unpack(opt$par)

  fit <- list(
    response = response, ref_date = ref_date, mu = p$mu, home = p$home,
    ratings = data.frame(team_id = teams, attack = p$att, defence = p$def),
    n_matches = nrow(train), rho = 0, par = opt$par, cov = NULL
  )
  # Step 2 uses actual goals for both models (see top of file).
  fit$rho <- fit_rho(fit, train, w)

  # Optional: how uncertain are the ratings? (used by the season sim)
  # Laplace approximation: near the optimum the objective is roughly a bowl
  # (quadratic), and the inverse of its curvature matrix (the Hessian) is the
  # covariance of the estimates. Because the ridge penalty acts like a normal
  # prior centred on 0, this is an approximate posterior for the ratings.
  # The Hessian assumes the response varies like a Poisson count (variance =
  # mean). xG totals vary less than goals do, so we scale the covariance by
  # the measured dispersion: the weighted average of (y - lambda)^2 / lambda.
  # Dispersion < 1 means the data are less noisy than Poisson, so the ratings
  # are better pinned down.
  if (compute_cov) {
    hess <- optimHess(opt$par, objective, gradient)
    eta_h <- p$mu + p$home + p$att[h] - p$def[a]
    eta_a <- p$mu + p$att[a] - p$def[h]
    pearson <- w * ((y_home - exp(eta_h))^2 / exp(eta_h) + (y_away - exp(eta_a))^2 / exp(eta_a))
    fit$dispersion <- sum(pearson) / (2 * sum(w))
    fit$cov <- fit$dispersion * solve(hess)
  }
  fit
}

# ---- Step 2: Dixon-Coles low-score correction -------------------------------

# tau multiplies the independent-Poisson probability of the four low
# scorelines. With rho < 0 (the usual case) 0-0 and 1-1 become more likely
# and 1-0 / 0-1 less likely. All other scorelines are unchanged (tau = 1).
# The four adjustments cancel out, so probabilities still sum to 1.
dc_tau <- function(x, y, lambda, gamma, rho) {
  ifelse(x == 0 & y == 0, 1 - lambda * gamma * rho,
    ifelse(x == 0 & y == 1, 1 + lambda * rho,
      ifelse(x == 1 & y == 0, 1 + gamma * rho,
        ifelse(x == 1 & y == 1, 1 - rho, 1)
      )
    )
  )
}

# Pick rho to maximise sum(w * log(tau)) over the training matches, holding
# the ratings fixed. Only the tau part of the Dixon-Coles likelihood depends
# on rho, so that is all we need to maximise.
fit_rho <- function(fit, train, w) {
  rates <- expected_goals(fit, train$home_team_id, train$away_team_id)
  objective <- function(rho) {
    tau <- dc_tau(train$home_goals, train$away_goals, rates$lambda, rates$gamma, rho)
    if (any(tau <= 0)) {
      return(Inf)
    } # rho outside the valid range
    -sum(w * log(tau))
  }
  optimize(objective, interval = c(-0.25, 0.25))$minimum
}

# ---- Prediction ----------------------------------------------------------------

# Ratings for teams the fit hasn't seen (e.g. promoted with no matches in the
# window): use the average of the three weakest rated teams, since promoted
# sides usually start near the bottom.
team_ratings <- function(fit, team_ids) {
  r <- fit$ratings
  weakest <- head(r[order(r$attack + r$defence), ], 3)
  idx <- match(team_ids, r$team_id)
  list(
    attack = ifelse(is.na(idx), mean(weakest$attack), r$attack[idx]),
    defence = ifelse(is.na(idx), mean(weakest$defence), r$defence[idx])
  )
}

expected_goals <- function(fit, home_ids, away_ids) {
  hr <- team_ratings(fit, home_ids)
  ar <- team_ratings(fit, away_ids)
  list(
    lambda = exp(fit$mu + fit$home + hr$attack - ar$defence),
    gamma = exp(fit$mu + ar$attack - hr$defence)
  )
}

# Probability of every scoreline: rows = home goals 0..max_goals, columns =
# away goals. Independent Poisson for each side, times the Dixon-Coles tau on
# the four low scores, renormalised for the tiny mass cut off above max_goals.
score_matrix <- function(lambda, gamma, rho, goals = max_goals) {
  m <- outer(dpois(0:goals, lambda), dpois(0:goals, gamma))
  m[1, 1] <- m[1, 1] * (1 - lambda * gamma * rho)
  m[1, 2] <- m[1, 2] * (1 + lambda * rho)
  m[2, 1] <- m[2, 1] * (1 + gamma * rho)
  m[2, 2] <- m[2, 2] * (1 - rho)
  m / sum(m)
}

# Home win = cells below the diagonal (home goals > away goals), draw = the
# diagonal, away win = above it.
outcome_probs <- function(m) {
  c(p_home = sum(m[lower.tri(m)]), p_draw = sum(diag(m)), p_away = sum(m[upper.tri(m)]))
}

predict_matches <- function(fit, home_ids, away_ids) {
  rates <- expected_goals(fit, home_ids, away_ids)
  probs <- t(mapply(
    \(l, g) outcome_probs(score_matrix(l, g, fit$rho)),
    rates$lambda, rates$gamma
  ))
  data.frame(
    p_home = probs[, "p_home"], p_draw = probs[, "p_draw"], p_away = probs[, "p_away"],
    exp_home_goals = rates$lambda, exp_away_goals = rates$gamma
  )
}

# Expected points for one side from a scoreline matrix: 3 * P(win) + 1 * P(draw).
expected_points <- function(m) {
  p <- outcome_probs(m)
  c(home = 3 * p[["p_home"]] + p[["p_draw"]], away = 3 * p[["p_away"]] + p[["p_draw"]])
}
