# Run the whole pipeline for one league, in order.
# Usage: Rscript R/run_all.R laliga
# Each step is also runnable on its own; see the header of each script.

args <- commandArgs(trailingOnly = TRUE)
league <- if (length(args) >= 1) args[1] else "laliga"

run_step <- function(script) {
  message("\n==== ", script, " ", league, " ====")
  status <- system2(file.path(R.home("bin"), "Rscript"), c(script, league))
  if (status != 0) stop(script, " failed (exit ", status, "); stopping.")
}

for (script in c(
  "R/snapshot.R", "R/data_store.R", "R/backtest.R",
  "R/luck_table.R", "R/update_season_sim.R"
)) {
  run_step(script)
}
