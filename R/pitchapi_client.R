# PitchAPI client: cached GETs with a daily call counter.
#
# The key PITCH_API_KEY is read from your user-level .Renviron (~/.Renviron)
# and nowhere else. It is only ever sent in the X-API-KEY header and is never
# printed or written to disk; httr2's .redact hides it in error output.

library(httr2)
library(jsonlite)

pitch_base_url <- "https://api.pitchapi.dev/v1"

get_pitch_key <- function() {
  # R loads a .Renviron in the working directory *instead of* the user one,
  # so a stray project-level file could hold (and leak) a key. Refuse it.
  if (file.exists(".Renviron")) {
    stop("Found a .Renviron in the project folder. Keep the key in ~/.Renviron only and delete the project copy.")
  }
  user_renviron <- path.expand("~/.Renviron")
  if (!file.exists(user_renviron)) stop("No user .Renviron found at ", user_renviron)
  # readRenviron() sets the variables in that file for this R session.
  readRenviron(user_renviron)
  key <- Sys.getenv("PITCH_API_KEY")
  if (!nzchar(key)) stop("PITCH_API_KEY is not set in ", user_renviron)
  key
}

# ---- Call counter ----------------------------------------------------------
# One CSV row per day: date, calls. It is shared by all leagues because the
# quota belongs to the key, not to a league. We write it after every call so
# a crash never loses the count.

read_calls_today <- function() {
  if (!file.exists(call_counter_path)) {
    return(0)
  }
  log <- read.csv(call_counter_path, stringsAsFactors = FALSE)
  today <- as.character(Sys.Date())
  if (!today %in% log$date) {
    return(0)
  }
  log$calls[log$date == today]
}

add_call <- function() {
  today <- as.character(Sys.Date())
  log <- if (file.exists(call_counter_path)) {
    read.csv(call_counter_path, stringsAsFactors = FALSE)
  } else {
    data.frame(date = character(), calls = integer())
  }
  if (today %in% log$date) {
    log$calls[log$date == today] <- log$calls[log$date == today] + 1
  } else {
    log <- rbind(log, data.frame(date = today, calls = 1))
  }
  ensure_dir(dirname(call_counter_path))
  write.csv(log, call_counter_path, row.names = FALSE)
  log$calls[log$date == today]
}

# A custom condition class lets snapshot.R catch "out of budget" separately
# from real errors: it stops downloading but still builds tables from cache.
budget_exhausted <- function(msg = sprintf(
                               "Daily cap of %d PitchAPI calls reached; rerun tomorrow to resume.", daily_call_cap
                             )) {
  structure(
    class = c("budget_exhausted", "error", "condition"),
    list(message = msg, call = NULL)
  )
}

# ---- Cached GET ------------------------------------------------------------
# If cache_file already exists we read it and make no call. Otherwise we call
# the API, and:
#   200            -> save the raw body to cache_file
#   404 / 403 etc. -> save the error body to "<cache_file>.err" so we don't
#                     retry a request that will never work
#   429 / 5xx      -> retried by httr2; if it still fails we stop the run
# Returns the parsed `data` element, or NULL if the API returned an error.

pitch_get_cached <- function(path, query = list(), cache_file, refresh = FALSE) {
  err_file <- paste0(cache_file, ".err")
  if (!refresh && file.exists(cache_file)) {
    return(fromJSON(cache_file, simplifyVector = FALSE)$data)
  }
  if (!refresh && file.exists(err_file)) {
    return(NULL)
  }

  if (read_calls_today() >= daily_call_cap) stop(budget_exhausted())

  req <- request(pitch_base_url) |>
    req_url_path_append(sub("^/", "", path)) |>
    req_url_query(!!!query) |>
    req_headers(`X-API-KEY` = get_pitch_key(), Accept = "application/json", .redact = "X-API-KEY") |>
    req_user_agent("soccer-match-model/0.1") |>
    # Free tier allows 600 calls/min; 8 per second keeps us well under it.
    req_throttle(rate = 8) |>
    req_retry(max_tries = 4, is_transient = \(r) resp_status(r) %in% c(429, 500, 502, 503, 504)) |>
    req_error(is_error = \(r) FALSE) |>
    req_timeout(60)

  resp <- req_perform(req)
  add_call()
  status <- resp_status(resp)
  ensure_dir(dirname(cache_file))

  if (status == 200) {
    # Save bytes as received (UTF-8) so accented team names survive.
    writeBin(resp_body_raw(resp), cache_file)
    return(fromJSON(cache_file, simplifyVector = FALSE)$data)
  }
  if (status %in% c(429, 500, 502, 503, 504)) {
    stop(sprintf("PitchAPI %s returned %d after retries; stopping.", path, status))
  }
  writeBin(resp_body_raw(resp), err_file)
  message(sprintf("PitchAPI %s returned %d (saved to %s)", path, status, basename(err_file)))
  NULL
}

# Look up a league id by name when config.R doesn't have one yet (1 call,
# cached). Used when this pipeline is pointed at a new league.
resolve_league_id <- function(league) {
  info <- league_info(league)
  if (!is.na(info$pitchapi_league_id)) {
    return(info$pitchapi_league_id)
  }
  all_leagues <- pitch_get_cached("/leagues", cache_file = file.path("data", "raw", "_leagues.json"))$leagues
  hits <- Filter(\(l) identical(l$name, info$pitchapi_name) && identical(l$country_code, info$pitchapi_country), all_leagues)
  if (length(hits) != 1) stop("Could not find a unique PitchAPI league: ", info$pitchapi_name, " (", info$pitchapi_country, ")")
  hits[[1]]$id
}
