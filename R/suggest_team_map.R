# Suggest football-data -> PitchAPI team-name pairs for a league.
#
# Usage: Rscript R/suggest_team_map.R premier_league
#
# Needs the cached PitchAPI match lists and football-data files (run
# R/snapshot.R first; it caches both even if it stops early). Prints, for
# every football-data name that isn't in data/team_name_map.csv yet, the
# best PitchAPI candidate and how it was found:
#   exact       identical names
#   normalised  identical after removing accents, case, punctuation and
#               common club prefixes/suffixes (FC, AC, AS, SC, ...)
#   fuzzy       closest by edit distance on the normalised names (REVIEW!)
# It writes the suggestions to output/<league>/team_map_suggestions.csv.
# Nothing is added to the real map automatically: a person checks the
# suggestions and copies the right rows into data/team_name_map.csv.

source("R/config.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(jsonlite)
})
source("R/snapshot.R")

normalise_name <- function(x) {
  x <- iconv(x, from = "UTF-8", to = "ASCII//TRANSLIT") # Málaga -> Malaga
  x <- tolower(x)
  x <- gsub("[^a-z0-9 ]", " ", x)
  # Drop words that clubs add or drop between sources.
  x <- gsub("\\b(fc|afc|ac|as|ss|ssc|sc|cf|us|rc|ogc|vfl|vfb|tsg|sv|fsv|1|04|05|1899|1846|1907|1910|hellas|calcio|olympique|stade|de)\\b", " ", x)
  trimws(gsub("\\s+", " ", x))
}

suggest_team_map <- function(league) {
  pitch_names <- unique(c(parse_matches(league)$home_team, parse_matches(league)$away_team))
  fd <- read_football_data(league)
  fd_names <- sort(unique(c(fd$HomeTeam, fd$AwayTeam)))
  existing <- read_csv(team_map_path, show_col_types = FALSE) |> filter(league == !!league)
  todo <- setdiff(fd_names, existing$football_data)

  pn <- normalise_name(pitch_names)
  suggestions <- bind_rows(lapply(todo, function(name) {
    if (name %in% pitch_names) {
      return(tibble(football_data = name, pitchapi = name, method = "exact"))
    }
    nn <- normalise_name(name)
    hit <- which(pn == nn)
    if (length(hit) == 1) {
      return(tibble(football_data = name, pitchapi = pitch_names[hit], method = "normalised"))
    }
    # Edit distance (adist) counts single-letter edits between strings; a
    # match where one name contains the other counts as distance 0.
    d <- as.vector(adist(nn, pn))
    d[grepl(nn, pn, fixed = TRUE) | vapply(pn, \(p) grepl(p, nn, fixed = TRUE), logical(1))] <- 0
    best <- which.min(d)
    tibble(football_data = name, pitchapi = pitch_names[best], method = sprintf("fuzzy (distance %d)", d[best]))
  }))
  unused <- setdiff(pitch_names, c(existing$pitchapi, suggestions$pitchapi))
  out_dir <- ensure_dir(output_dir(league))
  write_csv(suggestions, file.path(out_dir, "team_map_suggestions.csv"))
  print(suggestions, n = Inf)
  if (length(unused) > 0) message("PitchAPI names with no suggestion: ", paste(unused, collapse = ", "))
  invisible(suggestions)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  suggest_team_map(if (length(args) >= 1) args[1] else "laliga")
}
