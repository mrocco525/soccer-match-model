# Snapshot: download raw data for one league and build tidy tables.
#
# Usage (from the project root):
#   Rscript R/snapshot.R laliga            # full run
#   Rscript R/snapshot.R laliga 20         # test run: at most 20 new API calls
#
# Steps
#   1. PitchAPI season match lists (status=all), one call per season.
#   2. For each finished match: /shots (xG, xGOT) and /advanced (team stats).
#      Every response is cached under data/raw/<league>/ and never re-fetched,
#      except the current season's match list, which refreshes once a day.
#   3. football-data.co.uk odds files (downloaded by you into
#      data/raw/<league>/football_data/, see download_football_data()), joined to PitchAPI matches by
#      season + home + away (after mapping team names), then checked on date.
#   4. Tidy CSVs in data/processed/<league>/: matches, shots,
#      team_match_stats, odds, plus odds_join_log.

source("R/config.R")
source("R/pitchapi_client.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(purrr)
  library(tidyr)
})

# ---- Small helpers -----------------------------------------------------------

# Pull one field out of every element of a list, using NA when it's missing
# or NULL. vapply forces the result to the given type, so a bad value errors
# instead of silently turning a column into a list.
pluck_field <- function(items, ..., type = character(1)) {
  path <- c(...)
  vapply(items, function(item) {
    for (p in path) {
      item <- item[[p]]
      if (is.null(item)) {
        return(as(NA, class(type)))
      }
    }
    as(item, class(type))
  }, type)
}

# Count new calls made in this run so a test run can stop early.
run_state <- new.env()
run_state$new_calls <- 0
run_state$max_new_calls <- Inf

counted_get <- function(path, query = list(), cache_file, refresh = FALSE) {
  will_call <- refresh || !(file.exists(cache_file) || file.exists(paste0(cache_file, ".err")))
  if (will_call && run_state$new_calls >= run_state$max_new_calls) {
    stop(budget_exhausted(sprintf("Test cap of %d new calls reached.", run_state$max_new_calls)))
  }
  if (will_call) run_state$new_calls <- run_state$new_calls + 1
  pitch_get_cached(path, query, cache_file, refresh)
}

# ---- 1. Match lists -----------------------------------------------------------

# Past seasons never change, so one cached file each. The current season gets
# a dated file so it refreshes once per day (new results, rescheduled dates).
match_list_file <- function(league, season) {
  tag <- season_file_tag(season)
  name <- if (season == current_season) {
    sprintf("matches_%s_%s.json", tag, Sys.Date())
  } else {
    sprintf("matches_%s.json", tag)
  }
  file.path(raw_dir(league), "match_lists", name)
}

download_match_lists <- function(league) {
  league_id <- resolve_league_id(league)
  for (season in seasons) {
    counted_get(
      sprintf("/leagues/%s/matches", league_id),
      query = list(season = season, status = "all"),
      cache_file = match_list_file(league, season)
    )
  }
}

# Latest cached list for a season (for the current season, the newest date).
latest_match_list <- function(league, season) {
  files <- list.files(file.path(raw_dir(league), "match_lists"),
    pattern = paste0("^matches_", season_file_tag(season), ".*\\.json$"),
    full.names = TRUE
  )
  if (length(files) == 0) {
    return(NA_character_)
  }
  sort(files, decreasing = TRUE)[1]
}

parse_matches <- function(league) {
  map_dfr(seasons, function(season) {
    file <- latest_match_list(league, season)
    if (is.na(file)) {
      warning("No cached match list for ", season)
      return(NULL)
    }
    items <- fromJSON(file, simplifyVector = FALSE)$data$matches
    tibble(
      league = league,
      season = season,
      match_id = pluck_field(items, "id"),
      date = as.Date(pluck_field(items, "date")),
      time_utc = pluck_field(items, "time_utc"),
      status = pluck_field(items, "status"),
      home_team_id = pluck_field(items, "home_team", "id"),
      home_team = pluck_field(items, "home_team", "name"),
      away_team_id = pluck_field(items, "away_team", "id"),
      away_team = pluck_field(items, "away_team", "name"),
      home_goals = pluck_field(items, "score_home", type = integer(1)),
      away_goals = pluck_field(items, "score_away", type = integer(1))
    )
  }) |>
    # "Played" means finished or awarded, with a score. An awarded result
    # (Bundesliga 2024/25 Union Berlin v Bochum, given 0-2 after a lighter hit
    # Bochum's goalkeeper) counts in the league table, but the models leave it
    # out because the score was set off the pitch (see match_frame()).
    # Postponed/cancelled matches stay in the table (the season sim needs
    # unplayed fixtures) but are not played.
    mutate(is_played = status %in% c("finished", "awarded") & !is.na(home_goals) & !is.na(away_goals)) |>
    flag_league_matches()
}

# In a league season each team hosts each opponent exactly once. The match
# lists can also hold extra fixtures between the same pair, such as Serie A's
# 2022/23 relegation play-off (Spezia v Hellas Verona, a second "Spezia at
# home" match). Those keep their row but get is_league_match = FALSE, and
# the odds join, models, luck table and sim use league matches only.
# Within a season + home + away group, the league match is the first played
# one by date (a postponed-then-replayed fixture keeps its played row).
flag_league_matches <- function(matches) {
  matches |>
    group_by(season, home_team_id, away_team_id) |>
    arrange(desc(is_played), date, .by_group = TRUE) |>
    mutate(is_league_match = row_number() == 1) |>
    ungroup() |>
    arrange(season, date, match_id)
}

# ---- 2. Per-match shots and advanced stats ---------------------------------

# Windows file names ignore case but PitchAPI ids don't: in Ligue 1,
# m_0fwxH9 (Nice v Strasbourg 2021/22) and m_0FWXh9 (Nantes v Lorient 2025/26)
# are different matches but would share one cache file. Ids that collide this
# way with another id in the league get a suffix spelling out their case
# (1 = upper-case letter), so each has its own file. All other ids keep their
# plain file name, so the existing cache stays valid.
case_safe_stem <- function(ids) {
  lower <- tolower(ids)
  clash <- lower %in% lower[duplicated(lower)]
  mask <- vapply(strsplit(ids, ""), \(ch) paste(as.integer(ch %in% LETTERS), collapse = ""), character(1))
  ifelse(clash, paste0(ids, "_case", mask), ids)
}

# Cache stems for the league being processed, set from the full match list by
# set_cache_stems(). Ids not in the lookup fall back to their plain name.
cache_state <- new.env()
cache_state$stems <- character(0)

set_cache_stems <- function(match_ids) {
  cache_state$stems <- setNames(case_safe_stem(match_ids), match_ids)
}

cache_stem <- function(match_id) {
  stem <- unname(cache_state$stems[match_id])
  ifelse(is.na(stem), match_id, stem)
}

shots_file <- function(league, match_id) file.path(raw_dir(league), "shots", paste0(cache_stem(match_id), ".json"))
advanced_file <- function(league, match_id) file.path(raw_dir(league), "advanced", paste0(cache_stem(match_id), ".json"))

# Shots for every played match. Advanced stats only exist for recent seasons
# (in LaLiga, 2024/25 on; older matches return 404), so we probe first: within
# each season we go newest match first, and if the first `probe_n` advanced
# requests all fail, we skip advanced for the rest of that season. Cached
# errors count toward the probe, so reruns cost nothing.
probe_n <- 10

download_match_details <- function(league, played) {
  played <- arrange(played, season, desc(date))
  n <- nrow(played)
  advanced_ok <- 0
  advanced_failed <- 0
  skip_advanced <- FALSE
  for (i in seq_len(n)) {
    id <- played$match_id[i]
    # New season: reset the probe.
    if (i == 1 || played$season[i] != played$season[i - 1]) {
      advanced_ok <- 0
      advanced_failed <- 0
      skip_advanced <- FALSE
    }
    counted_get(sprintf("/matches/%s/shots", id), cache_file = shots_file(league, id))
    if (!skip_advanced) {
      result <- counted_get(sprintf("/matches/%s/advanced", id), cache_file = advanced_file(league, id))
      if (is.null(result)) advanced_failed <- advanced_failed + 1 else advanced_ok <- advanced_ok + 1
      if (advanced_ok == 0 && advanced_failed >= probe_n) {
        skip_advanced <- TRUE
        message(sprintf(
          "  %s: no advanced stats in the %d newest matches; skipping advanced for this season",
          played$season[i], probe_n
        ))
      }
    }
    if (i %% 100 == 0 || i == n) {
      message(sprintf("  match details %d/%d (calls today: %d)", i, n, read_calls_today()))
    }
  }
}

# One row per shot as the feed gives it. Shots come grouped by period
# (FirstHalf/SecondHalf); we flatten them and keep the period as a column.
# Duplicates are handled later, across the whole league, by dedupe_shots().
parse_shots_file <- function(file, match_id) {
  periods <- fromJSON(file, simplifyVector = FALSE)$data$periods
  rows <- map_dfr(periods, function(p) {
    s <- p$shots
    if (length(s) == 0) {
      return(NULL)
    }
    tibble(
      match_id = match_id,
      period = p$period,
      shot_id = pluck_field(s, "id"),
      team_id = pluck_field(s, "team_id"),
      player_id = pluck_field(s, "player", "id"),
      player_name = pluck_field(s, "player", "name"),
      minute = pluck_field(s, "minute", type = integer(1)),
      x = pluck_field(s, "x", type = numeric(1)),
      y = pluck_field(s, "y", type = numeric(1)),
      xg = pluck_field(s, "expected_goals", type = numeric(1)),
      xgot = pluck_field(s, "expected_goals_on_target", type = numeric(1)),
      # The feed's is_on_target is also TRUE for shots a defender blocked. The
      # standard definition of a shot on target leaves those out. is_blocked
      # is only present when TRUE.
      is_on_target = pluck_field(s, "is_on_target", type = logical(1)) &
        !coalesce(pluck_field(s, "is_blocked", type = logical(1)), FALSE),
      is_inside_box = pluck_field(s, "is_inside_box", type = logical(1)),
      shot_type = pluck_field(s, "shot_type"),
      situation = pluck_field(s, "situation"),
      event_type = pluck_field(s, "event_type")
    )
  })
  if (nrow(rows) == 0) {
    return(rows)
  }
  rows |>
    # Own goals appear in the feed as a "Goal" by the defender's team, struck
    # from near their own goal line (x < 50 on a pitch where attackers shoot
    # toward x = 105), with xG = 0 and no xGOT. They are kept but flagged, and
    # left out of the team's shot counts (their xG is 0 either way).
    mutate(is_own_goal = event_type == "Goal" & x < 50 & coalesce(xg, 0) == 0 & is.na(xgot))
}

parse_shots <- function(league, match_ids) {
  have <- match_ids[file.exists(shots_file(league, match_ids))]
  map_dfr(have, \(id) parse_shots_file(shots_file(league, id), id))
}

# Shot ids must be unique within a league (the data store's primary key).
#   - Exact duplicates (every column identical) are dropped: one copy is kept.
#   - The same shot id with different values is a conflict. Every copy goes to
#     the log, and one is kept by this rule: prefer the copy whose team_id is
#     one of that match's two teams, then the earliest match date, then the
#     first in feed order.
# Returns the kept shots plus a log (one row per conflicting copy, with
# kept = TRUE/FALSE) and the counts.
dedupe_shots <- function(shots, matches) {
  empty_log <- shots[0, ] |> mutate(team_in_match = logical(0), kept = logical(0))
  if (nrow(shots) == 0) {
    return(list(shots = shots, log = empty_log, n_exact = 0L, n_conflict_ids = 0L))
  }
  exact <- duplicated(shots)
  shots <- shots[!exact, ]

  conflict_ids <- unique(shots$shot_id[duplicated(shots$shot_id)])
  if (length(conflict_ids) == 0) {
    return(list(shots = shots, log = empty_log, n_exact = sum(exact), n_conflict_ids = 0L))
  }

  teams <- matches |> select(match_id, date, home_team_id, away_team_id)
  conflicts <- shots |>
    mutate(feed_order = row_number()) |>
    filter(shot_id %in% conflict_ids) |>
    left_join(teams, by = "match_id") |>
    mutate(team_in_match = team_id == home_team_id | team_id == away_team_id) |>
    group_by(shot_id) |>
    arrange(desc(coalesce(team_in_match, FALSE)), date, feed_order, .by_group = TRUE) |>
    mutate(kept = row_number() == 1) |>
    ungroup()

  drop_rows <- conflicts$feed_order[!conflicts$kept]
  kept_shots <- shots[-drop_rows, ]
  log <- conflicts |> select(-feed_order, -date, -home_team_id, -away_team_id)
  list(shots = kept_shots, log = log, n_exact = sum(exact), n_conflict_ids = length(conflict_ids))
}

# One row per team per match. flatten = TRUE turns nested objects such as
# possession_value.xt_total into columns; we then swap dots for underscores.
parse_advanced <- function(league, match_ids) {
  have <- match_ids[file.exists(advanced_file(league, match_ids))]
  map_dfr(have, function(id) {
    teams <- fromJSON(advanced_file(league, id), simplifyVector = TRUE, flatten = TRUE)$data$teams
    if (is.null(teams) || NROW(teams) == 0) {
      return(NULL)
    }
    teams <- as_tibble(teams)
    names(teams) <- gsub("\\.", "_", names(teams))
    teams |>
      select(-any_of("team_name")) |>
      mutate(match_id = id, .before = 1)
  })
}

# Two rows per played match (home side and away side), with goals, xG summed
# from shots, and the advanced stats. shots_available says whether the shots
# response exists; a team with zero shots then correctly gets xG = 0.
build_team_match_stats <- function(league, matches, shots, advanced) {
  played <- filter(matches, is_played)
  sides <- bind_rows(
    played |> transmute(league, season, match_id, date,
      team_id = home_team_id, team = home_team, opponent_id = away_team_id,
      opponent = away_team, is_home = TRUE, goals_for = home_goals, goals_against = away_goals
    ),
    played |> transmute(league, season, match_id, date,
      team_id = away_team_id, team = away_team, opponent_id = home_team_id,
      opponent = home_team, is_home = FALSE, goals_for = away_goals, goals_against = home_goals
    )
  )
  shots_ok <- played$match_id[file.exists(shots_file(league, played$match_id))]

  shot_totals <- shots |>
    filter(!is_own_goal) |>
    group_by(match_id, team_id) |>
    summarise(
      shots = n(), shots_on_target = sum(is_on_target, na.rm = TRUE),
      xg = sum(xg, na.rm = TRUE), xgot = sum(xgot, na.rm = TRUE), .groups = "drop"
    )

  out <- sides |>
    left_join(shot_totals, by = c("match_id", "team_id")) |>
    left_join(
      rename(shot_totals,
        opponent_id = team_id, shots_against = shots,
        shots_on_target_against = shots_on_target, xg_against = xg, xgot_against = xgot
      ),
      by = c("match_id", "opponent_id")
    ) |>
    mutate(
      shots_available = match_id %in% shots_ok,
      # No shot rows + shots response present = the team had no shots.
      across(
        c(
          shots, shots_on_target, xg, xgot, shots_against,
          shots_on_target_against, xg_against, xgot_against
        ),
        \(v) if_else(shots_available & is.na(v), 0, as.numeric(v))
      )
    )

  if (nrow(advanced) > 0) {
    out <- left_join(out, advanced, by = c("match_id", "team_id"))
  }
  arrange(out, date, match_id, desc(is_home))
}

# ---- 3. football-data.co.uk odds ---------------------------------------------

# football-data.co.uk files are for private use, so they are not part of the
# repo. Download them yourself from https://www.football-data.co.uk/data.php
# and save each season as data/raw/<league>/football_data/<CODE>_<yyyy>.csv,
# e.g. data/raw/laliga/football_data/SP1_2122.csv for LaLiga 2021/22
# (codes: SP1, E0, D1, I1, F1). This function only checks for them and lists
# what's missing or out of date. Set FD_AUTO_DOWNLOAD=1 to have it fetch the
# missing files (and refresh the current season's once a day) for you.
download_football_data <- function(league, auto = Sys.getenv("FD_AUTO_DOWNLOAD") == "1") {
  info <- league_info(league)
  dir <- ensure_dir(file.path(raw_dir(league), "football_data"))
  for (season in seasons) {
    code <- fd_season_code(season)
    file <- file.path(dir, sprintf("%s_%s.csv", info$fd_code, code))
    url <- sprintf("https://www.football-data.co.uk/mmz4281/%s/%s.csv", code, info$fd_code)
    # Finished seasons never change; the current one changes weekly.
    stale <- file.exists(file) && season == current_season && as.Date(file.mtime(file)) < Sys.Date()
    if (file.exists(file) && !(auto && stale)) {
      if (stale) message(sprintf("  %s is from %s; download a fresh copy from %s", file, as.Date(file.mtime(file)), url))
      next
    }
    if (auto) {
      message("Downloading ", url)
      download.file(url, file, mode = "wb", quiet = TRUE)
    } else {
      message(sprintf("  Missing odds file %s: download %s and save it there", file, url))
    }
  }
}

# Turn three decimal odds into probabilities with the bookmaker margin removed.
# 1/odds gives "implied" probabilities that sum to more than 1 (the margin, or
# vig). Dividing each by their sum rescales them to sum to exactly 1. This is
# the simple proportional method; it ignores favourite-longshot bias.
no_vig <- function(odds_h, odds_d, odds_a) {
  implied <- cbind(1 / odds_h, 1 / odds_d, 1 / odds_a)
  implied / rowSums(implied)
}

read_football_data <- function(league) {
  info <- league_info(league)
  map_dfr(seasons, function(season) {
    file <- file.path(
      raw_dir(league), "football_data",
      sprintf("%s_%s.csv", info$fd_code, fd_season_code(season))
    )
    if (!file.exists(file)) {
      return(NULL)
    }
    # Column sets change by season, so read everything as text and select by
    # name; columns a season lacks are added as NA.
    raw <- read_csv(file,
      col_types = cols(.default = col_character()),
      locale = locale(encoding = "latin1"), show_col_types = FALSE
    )
    keep <- c(
      "Date", "HomeTeam", "AwayTeam", "FTHG", "FTAG",
      "PSCH", "PSCD", "PSCA", "AvgCH", "AvgCD", "AvgCA", "BFECH", "BFECD", "BFECA"
    )
    for (col in setdiff(keep, names(raw))) raw[[col]] <- NA_character_
    raw |>
      select(all_of(keep)) |>
      filter(!is.na(HomeTeam), HomeTeam != "") |>
      mutate(
        season = season,
        # Dates are dd/mm/yyyy; a few old files use two-digit years.
        fd_date = as.Date(Date, tryFormats = c("%d/%m/%Y", "%d/%m/%y")),
        across(c(FTHG, FTAG), as.integer),
        across(PSCH:BFECA, as.numeric)
      )
  })
}

# Pick the closing line per match: Pinnacle close if all three prices exist,
# else the market-average close, else the Betfair Exchange close.
add_market_probs <- function(fd) {
  has <- function(a, b, c) !is.na(a) & !is.na(b) & !is.na(c) & a > 1 & b > 1 & c > 1
  src <- case_when(
    has(fd$PSCH, fd$PSCD, fd$PSCA) ~ "pinnacle_close",
    has(fd$AvgCH, fd$AvgCD, fd$AvgCA) ~ "avg_close",
    has(fd$BFECH, fd$BFECD, fd$BFECA) ~ "betfair_exchange_close",
    TRUE ~ NA_character_
  )
  odds_h <- case_when(src == "pinnacle_close" ~ fd$PSCH, src == "avg_close" ~ fd$AvgCH, src == "betfair_exchange_close" ~ fd$BFECH)
  odds_d <- case_when(src == "pinnacle_close" ~ fd$PSCD, src == "avg_close" ~ fd$AvgCD, src == "betfair_exchange_close" ~ fd$BFECD)
  odds_a <- case_when(src == "pinnacle_close" ~ fd$PSCA, src == "avg_close" ~ fd$AvgCA, src == "betfair_exchange_close" ~ fd$BFECA)
  p <- no_vig(odds_h, odds_d, odds_a)
  fd |> mutate(
    market_source = src,
    market_p_home = p[, 1], market_p_draw = p[, 2], market_p_away = p[, 3],
    # Margin = how far the implied probabilities sum above 1.
    market_margin = 1 / odds_h + 1 / odds_d + 1 / odds_a - 1
  )
}

# Join odds to PitchAPI matches on season + home + away team (after mapping
# football-data names to PitchAPI names), then check the dates agree. We don't
# join on date because PitchAPI dates are UTC, football-data's are UK local,
# and rescheduled matches can shift. Anything that doesn't line up is logged.
build_odds <- function(league, matches) {
  name_map <- read_csv(team_map_path, show_col_types = FALSE, locale = locale(encoding = "UTF-8")) |>
    filter(league == !!league)
  fd <- read_football_data(league) |> add_market_probs()

  unmapped <- setdiff(unique(c(fd$HomeTeam, fd$AwayTeam)), name_map$football_data)
  fd <- fd |>
    left_join(select(name_map, HomeTeam = football_data, home_team = pitchapi), by = "HomeTeam") |>
    left_join(select(name_map, AwayTeam = football_data, away_team = pitchapi), by = "AwayTeam")

  keyed <- matches |>
    filter(is_league_match) |>
    select(season, match_id, home_team, away_team, date, is_played)
  joined <- fd |> left_join(keyed, by = c("season", "home_team", "away_team"))

  # A season+home+away key must hit at most one PitchAPI match.
  dup <- joined |>
    count(season, HomeTeam, AwayTeam) |>
    filter(n > 1)
  if (nrow(dup) > 0) stop("Odds join produced duplicate keys; check team_name_map.csv")

  odds <- joined |>
    filter(!is.na(match_id)) |>
    mutate(date_diff_days = as.numeric(fd_date - date), date_check_ok = abs(date_diff_days) <= 1) |>
    transmute(
      league = league, season, match_id, fd_date, fd_home = HomeTeam, fd_away = AwayTeam,
      fd_home_goals = FTHG, fd_away_goals = FTAG, date_diff_days, date_check_ok,
      market_source, market_p_home, market_p_draw, market_p_away, market_margin,
      PSCH, PSCD, PSCA, AvgCH, AvgCD, AvgCA, BFECH, BFECD, BFECA
    )

  join_log <- bind_rows(
    tibble(issue = "unmapped_team_name", team = unmapped),
    joined |> filter(is.na(match_id)) |>
      transmute(issue = "odds_row_without_pitchapi_match", season, home = HomeTeam, away = AwayTeam, fd_date),
    matches |> filter(is_played, is_league_match, !match_id %in% odds$match_id) |>
      transmute(issue = "played_match_without_odds_row", season, match_id, home = home_team, away = away_team, date),
    matches |> filter(!is_league_match) |>
      transmute(issue = "extra_fixture_not_in_league_table", season, match_id, home = home_team, away = away_team, date),
    odds |> filter(!date_check_ok) |>
      transmute(issue = "date_mismatch_over_1_day", season, match_id, home = fd_home, away = fd_away, fd_date, date_diff_days)
  )
  list(odds = odds, join_log = join_log)
}

# ---- 4. Main -------------------------------------------------------------------

run_snapshot <- function(league, max_new_calls = Inf) {
  run_state$new_calls <- 0
  run_state$max_new_calls <- max_new_calls
  ensure_dir(raw_dir(league))
  out_dir <- ensure_dir(processed_dir(league))
  complete <- TRUE

  # Downloads stop cleanly when the daily cap (or test cap) is hit; we still
  # build tables from whatever is cached so far.
  tryCatch(
    {
      message("Match lists...")
      download_match_lists(league)
      matches <- parse_matches(league)
      set_cache_stems(matches$match_id)
      played_ids <- matches$match_id[matches$is_played]
      message(sprintf("Match details for %d played matches...", length(played_ids)))
      # Awarded matches aren't modelled, so their shots aren't needed.
      download_match_details(league, filter(matches, is_played, status != "awarded"))
    },
    budget_exhausted = function(e) {
      message("STOPPED EARLY: ", conditionMessage(e))
      complete <<- FALSE
    }
  )
  download_football_data(league)

  message("Building tidy tables...")
  if (all(is.na(vapply(seasons, \(s) latest_match_list(league, s), character(1))))) {
    message("No match lists cached yet for ", league, "; nothing to build. Rerun after the cap resets.")
    return(invisible(FALSE))
  }
  matches <- parse_matches(league)
  set_cache_stems(matches$match_id)
  played_ids <- matches$match_id[matches$is_played]
  shots_out <- dedupe_shots(parse_shots(league, played_ids), matches)
  shots <- shots_out$shots
  advanced <- parse_advanced(league, played_ids)
  team_match_stats <- build_team_match_stats(league, matches, shots, advanced)
  odds_out <- build_odds(league, matches)

  write_csv(matches, file.path(out_dir, "matches.csv"))
  write_csv(shots, file.path(out_dir, "shots.csv"))
  write_csv(shots_out$log, file.path(out_dir, "shot_duplicates_log.csv"), na = "")
  message(sprintf(
    "duplicate shots: %d exact copies dropped | %d shot ids with conflicting values (see shot_duplicates_log.csv)",
    shots_out$n_exact, shots_out$n_conflict_ids
  ))
  write_csv(team_match_stats, file.path(out_dir, "team_match_stats.csv"))
  write_csv(odds_out$odds, file.path(out_dir, "odds.csv"))
  write_csv(odds_out$join_log, file.path(out_dir, "odds_join_log.csv"), na = "")

  message(sprintf(
    "matches: %d (%d played) | shots: %d | team_match_stats: %d | odds joined: %d",
    nrow(matches), length(played_ids), nrow(shots), nrow(team_match_stats), nrow(odds_out$odds)
  ))
  if (nrow(odds_out$join_log) > 0) {
    message("Odds join issues (also in odds_join_log.csv):")
    print(count(odds_out$join_log, issue), n = Inf)
  }
  message(sprintf("New API calls this run: %d | calls today: %d", run_state$new_calls, read_calls_today()))
  if (!complete) message("Snapshot is INCOMPLETE. Rerun tomorrow to resume from the cache.")
  invisible(complete)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  league <- if (length(args) >= 1) args[1] else "laliga"
  max_calls <- if (length(args) >= 2) as.numeric(args[2]) else Inf
  run_snapshot(league, max_calls)
}
