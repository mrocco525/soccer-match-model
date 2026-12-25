# Soccer match and season model (five European leagues)

A Dixon-Coles match model fit two ways, on goals and on expected goals (xG), tested walk-forward against the closing betting market in LaLiga, the Premier League, the Bundesliga, Serie A and Ligue 1. It also produces a luck table and a Monte Carlo simulation of the rest of each season. Written in R, with DuckDB as the data store.

The short version, in plain English, is in [findings.md](findings.md).

## Question

1. Does a simple team-strength model built on **xG** predict match results better than the same model built on **goals**?
2. Does either model know anything the **closing market** doesn't, and in which league is the closing line hardest to beat?
3. Which teams' points tables flatter or undersell them this season, and what does that imply for the title and relegation races?

## Data

| League | football-data code | Fixtures 2021/22–2026/27 | Played | Shots | Played matches with closing odds |
|---|---|---|---|---|---|
| LaLiga | `SP1` | 2,279 (1) | 2,071 | 50,996 | 2,071 of 2,071 |
| Premier League | `E0` | 2,280 | 2,060 | 53,867 | 2,060 of 2,060 |
| Bundesliga | `D1` | 1,836 | 1,656 | 44,338 | 1,656 of 1,656 |
| Serie A | `I1` | 2,281 (2) | 2,061 | 52,671 | 2,060 of 2,060 (excludes 1 play-off) |
| Ligue 1 | `F1` | 1,985 (3) | 1,804 | 44,994 | 1,804 of 1,804 |

Expected fixture counts are 380 per season for 20 clubs and 306 for 18:
1. LaLiga is one short of 2,280: PitchAPI doesn't list Mallorca v Girona (2023/24), which is in football-data.co.uk.
2. Serie A is one over 2,280: the 2022/23 Spezia v Hellas Verona relegation tiebreak play-off. It is in "Played" but kept out of league tables and models.
3. Ligue 1 is one over the expected 1,984 (380 + 380 + 4 × 306): the abandoned first Montpellier v Clermont (2023/24), which PitchAPI keeps as a cancelled fixture next to the replay. It is not counted as played.

- **Sources:**
  - [PitchAPI](https://pitchapi.dev) (free tier) supplies fixtures and results, every shot with xG and xGOT, and team advanced stats.
  - [football-data.co.uk](https://www.football-data.co.uk) supplies closing 1X2 odds.
- **Joining:** odds rows are matched to PitchAPI matches on season + home team + away team, using `data/team_name_map.csv` (for example `Ath Madrid` → `Atlético Madrid`, `Paris SG` → `Paris Saint-Germain`). The dates are then checked.
  - Fuzzy name suggestions are reviewed by hand, never auto-applied. The fuzzy matcher proposed `Paris SG` → `Paris FC` and `Man City` → `Man United`.
  - Every played league match in all five leagues has a closing line.
  - The leftovers are logged in `data/processed/<league>/odds_join_log.csv`: one LaLiga odds row PitchAPI doesn't list (Mallorca v Girona 2023/24), and the non-league extras (Serie A 2022/23's Spezia v Verona tiebreak play-off, and Ligue 1 2023/24's abandoned first Montpellier v Clermont).
- **Market benchmark:** closing no-vig probabilities. The source is Pinnacle's close (`PSC*`) where all three prices exist, otherwise the market-average close (`AvgC*`). "No-vig" means each 1/odds is divided by their sum, so the three probabilities add to 1.
- **Special matches:**
  - **Extra fixtures** between the same pair, such as play-offs and abandoned originals, are flagged `is_league_match = FALSE` and left out of the models and tables.
  - **Awarded results** (Bundesliga 2024/25 Union Berlin v Bochum, 0–2) count in league tables but are left out of model fitting, because the score was decided off the pitch.
  - **Own goals** appear in the shot feed as "shots" by the conceding team. They are flagged and left out of shot counts; their xG is 0.
- **League formats and points deductions** are data, not code:
  - `data/league_formats.csv` holds team counts and relegation places per season. Ligue 1 cut from 20 to 18 clubs in 2023/24 by relegating 4 in 2022/23.
  - `data/point_deductions.csv` lists every deduction with its date and source: Juventus, Everton, Nottingham Forest, and four one-point Ligue 1 cases.
- **Data checks:** after loading into DuckDB, 11 checks run and stop the pipeline on failure. All 11 pass in all five leagues:
  - no duplicate ids
  - no shot by a team that isn't in that match
  - two team rows per match
  - scores agree between the two sources
  - xG present for every played match
  - market probabilities present and summing to 1

  The "shot by a team not in that match" check was added after a real bug, below. The schema is in [docs/schema.md](docs/schema.md), and every column is described in [data_dictionary.md](data_dictionary.md).
- **A bug worth knowing about:** two Ligue 1 match ids differ only in letter case (`m_0fwxH9`, `m_0FWXh9`), and Windows file names ignore case. So both matches read one cached shots file, and one match got the other's 27 shots. Colliding ids now get a case-spelling suffix in their cache file name. Exact-duplicate shots are dropped, and conflicting copies are logged by rule. No league has any duplicate shots once this is fixed.
- **Advanced stats** (xT, VAEP, PPDA, ...) exist from 2024/25 on, and for every season in the Premier League. They are stored but not used by the models.

### Data sources and terms

- **PitchAPI** ([pitchapi.dev](https://pitchapi.dev)), free tier: fixtures, results, shots with xG/xGOT and advanced team stats. Redistribution is allowed under its [terms](https://pitchapi.dev/terms), so the tidy tables built from it are committed in `data/processed/<league>/` (`matches`, `shots`, `team_match_stats`). A key is needed only to rebuild them.
- **football-data.co.uk** ([football-data.co.uk](https://www.football-data.co.uk)): closing 1X2 odds. This data is for private use, so **no odds files are included**: neither the raw files nor the joined `odds.csv`, nor the per-match backtest predictions, which contain each match's closing-line probabilities. Only aggregated results built from them are committed: log loss, Brier scores, regressions and calibration charts.
  - To rebuild, download the main-league files yourself from [football-data.co.uk/data.php](https://www.football-data.co.uk/data.php): `SP1` (LaLiga), `E0` (Premier League), `D1` (Bundesliga), `I1` (Serie A) and `F1` (Ligue 1), for seasons 2021/22–2026/27.
  - Save each as `data/raw/<league>/football_data/<CODE>_<yyyy>.csv`, for example `data/raw/laliga/football_data/SP1_2122.csv` for LaLiga 2021/22.
  - `R/snapshot.R` reads them from there, and lists any that are missing or out of date.
- **Not committed:** raw API responses (`data/raw/`), the DuckDB file, the odds table and the per-match predictions are all rebuilt locally by the scripts. Rebuilding the PitchAPI cache takes roughly two API calls per played match.
- **Points deductions and league formats** come from public reports, with a source URL on every row of `data/point_deductions.csv` and `data/league_formats.csv`.

## Method

### Model ([R/models.R](R/models.R))

Every team gets an attack rating and a defence rating, and the league gets one home-advantage term:

```
expected home goals = exp(mu + home + attack[home team] - defence[away team])
expected away goals = exp(mu        + attack[away team] - defence[home team])
```

- **Ratings** come from maximising a time-weighted Poisson log-likelihood. The **goals model** uses goals scored as the response; the **xG model** uses each team's xG total in the match. Dropping the `log(y!)` term lets the Poisson likelihood take non-integer xG.
- **Time decay:** a match played `t` days ago has weight `exp(-xi * t)`, with `xi = 0.0065 / 3.5` per day. That is Dixon & Coles's (1997) value converted from half-weeks to days, giving a half-life of about a year. It was fixed in advance, not tuned on the test seasons. Only the last two years of matches are used.
- **Ridge penalty** (`2 * (attack² + defence²)`): pulls ratings toward average when a team has few matches, such as a promoted club in August. Teams with no matches in the window start at the average of the three weakest rated teams.
- **Dixon-Coles low-score correction:** with the ratings fixed, a single `rho` is fitted to actual scorelines. It adjusts P(0-0), P(1-0), P(0-1) and P(1-1), which independent Poisson gets slightly wrong. The original paper fits everything jointly; this two-step version is a close approximation and lets both models share one code path.
- **Outputs:** an 11×11 scoreline probability matrix per match, from which P(home/draw/away) and expected goals follow.

### Season simulation ([R/update_season_sim.R](R/update_season_sim.R))

Each remaining fixture is played 10,000 times by sampling a scoreline from the xG model's Dixon-Coles probabilities. In the default runs each simulation first draws a fresh set of ratings from the fit's Laplace covariance (rating uncertainty).
- Final tables apply points deductions in force and rank by points, then goal difference, then goals scored.
- Cut-offs come from `data/league_formats.csv`.
- Ratings are frozen within each simulated season, with **no rating drift**: the sim backtest (386 team-seasons, five leagues) showed no overconfidence, so drift wasn't added.

### Walk-forward test ([R/backtest.R](R/backtest.R))

- Seasons 2022/23 to 2025/26: 1,223 (Bundesliga) to 1,520 matches per league, in weekly blocks. A block is 7 days starting on a Tuesday. The match feed has no round numbers, and calendar blocks guarantee no look-ahead.
- Before each block, both models are refit on matches played before that Tuesday, then predict the block.
- The xG model is also scored after **sharpness recalibration** (temperature scaling, with T fitted on earlier seasons only), which is the headline xG model. See [Sharpness recalibration](#sharpness-recalibration).
- Scoring uses log loss and Brier score on the same matches for every source, a calibration plot, and the logistic regression `outcome ~ logit(p_market) + logit(p_model)`. That regression is fit on match × outcome rows, with 95% CIs from a bootstrap that resamples whole weekly blocks (1,000 resamples).

## Results

### Log loss by league, 2022/23–2025/26 (lower is better)

The headline xG model is the **recalibrated** one: the raw xG model's probabilities sharpened by a temperature fitted on earlier seasons only (see [Sharpness recalibration](#sharpness-recalibration)). The raw xG model and the goals model are kept for comparison.

| League | Matches | Goals model | xG model (raw) | **xG model (recalibrated)** | Market (closing) |
|---|---|---|---|---|---|
| LaLiga | 1,519 | 0.981 | 0.976 | **0.971** | **0.959** |
| Premier League | 1,520 | 0.987 | 0.978 | **0.977** | **0.960** |
| Bundesliga | 1,223 | 0.996 | 0.989 | **0.988** | **0.969** |
| Serie A | 1,520 | 0.990 | 0.995 | **0.992** | **0.967** |
| Ligue 1 | 1,298 | 1.002 | 1.001 | **1.001** | **0.978** |

A uniform 1/3 guess scores 1.099. Brier scores rank the same way (`output/cross_league_metrics.csv`). Per-season numbers and charts are in `output/<league>/backtest_metrics.csv` and `docs/log_loss_<league>.png`.

- **The market beats every model in every league overall,** and in 18 of 20 league-seasons. The two exceptions are single-season near-ties: Bundesliga 2022/23, where both xG versions edge it by 0.0005–0.0011, and LaLiga 2022/23, where the recalibrated model edges it by 0.0005. That is the expected result: closing prices already include team news, injuries and lineups, and a lot of money is staked on them.
- **xG beats goals in LaLiga, the Premier League and the Bundesliga:** by 0.005–0.009 per match like for like (raw xG vs goals), and 0.008–0.010 after recalibration.
- **The two tie in Ligue 1.**
- **In Serie A xG gives no edge over goals:** the gap goes the other way (goals 0.990, raw xG 0.995), but within noise ([docs/serie_a_xg_check.md](docs/serie_a_xg_check.md)).
- **Ligue 1 is the least predictable league for everyone,** including the market.

### Where is the closing line hardest to beat?

Gap = model log loss − market log loss on the same matches, with a 95% weekly-block bootstrap interval:

| League | Goals model gap | xG model (raw) gap | xG model (recalibrated) gap |
|---|---|---|---|
| LaLiga | 0.022 [0.012, 0.031] | 0.017 [0.009, 0.025] | **0.012** [0.002, 0.021] |
| Premier League | 0.026 [0.016, 0.036] | 0.017 [0.008, 0.027] | **0.016** [0.007, 0.026] |
| Bundesliga | 0.027 [0.017, 0.037] | 0.019 [0.010, 0.029] | **0.019** [0.009, 0.028] |
| Serie A | **0.023** [0.014, 0.031] | 0.028 [0.019, 0.035] | 0.025 [0.017, 0.032] |
| Ligue 1 | 0.023 [0.014, 0.032] | 0.023 [0.014, 0.032] | **0.023** [0.013, 0.032] |

![Gap to market by league](docs/cross_league_gap.png)

The best model in each league falls short of the market by 0.012–0.023.
- **Hardest: Serie A and Ligue 1.** The best model is still 0.023 behind in Serie A, where that model is the goals model, and 0.022 behind in Ligue 1.
- **Closest: LaLiga,** at 0.012 with the recalibrated xG model.
- **How firm:** the intervals overlap, so this ranking is suggestive, not firm. Every interval stays above zero: no model matches the market in any league.

### Does either model add information beyond the market?

Coefficient on logit(model) in `outcome ~ logit(market) + logit(model)`, with 95% CIs:

| League | Goals model | xG model (raw) | xG model (recalibrated) |
|---|---|---|---|
| LaLiga | −0.11 [−0.43, 0.23] | 0.16 [−0.23, 0.58] | 0.13 [−0.18, 0.47] |
| Premier League | −0.20 [−0.49, 0.08] | 0.07 [−0.26, 0.39] | 0.05 [−0.23, 0.33] |
| Bundesliga | **−0.36 [−0.67, −0.02]** | −0.26 [−0.68, 0.22] | −0.25 [−0.64, 0.22] |
| Serie A | −0.19 [−0.48, 0.12] | **−0.49 [−0.89, −0.07]** | **−0.48 [−0.86, −0.10]** |
| Ligue 1 | −0.20 [−0.51, 0.13] | −0.14 [−0.51, 0.22] | −0.14 [−0.43, 0.16] |

**No model shows reliable positive information beyond the closing line in any league. No betting-profit claim is made or implied.**

**About the negative coefficients.** The goals model's coefficient is negative in all five leagues, but its interval excludes zero only in the Bundesliga. The other interval that excludes zero is Serie A's xG model, investigated in [docs/serie_a_xg_check.md](docs/serie_a_xg_check.md).
- **What a negative coefficient means:** holding the market fixed, the model's *disagreements* with the market point the wrong way. Where the goals model rates a side higher than the closing line does, that side does slightly *worse* than the market alone predicts. The best combination is "the market, pushed a little away from the model". The market coefficients, 1.2–1.4 in those regressions, say the same thing from the other side.
- **What it does not mean: flatness.** I first blamed Serie A's negative xG coefficient on the model being flatter than the market. That was wrong. The regression works on logit(model), so it can rescale a flat model, and flatness alone would give a positive coefficient, not a negative one. Sharpening the model (below) left the Serie A coefficient unchanged at −0.48.
- **A plausible cause, not tested here:** goal-based ratings partly chase finishing and goalkeeping luck that doesn't persist. Where the market moves toward recent scorelines less than the goals model does, the residual leans against the model.
- **How much weight to give it:** five negative signs out of five is somewhat telling (about a 1-in-32 chance if the true coefficients were zero and signs were random). But only 2 of the 10 raw-model intervals exclude zero, and the leagues share one model design. Read it as "these models' disagreements with the market are not useful, and are slightly harmful", not as a tradable signal.

### Sharpness recalibration

The raw xG model's probabilities are flatter than the market's. Each probability is raised to a power T and the three are renormalised, with one T per league per season. T is fitted only on earlier seasons' walk-forward predictions, so there is no look-ahead.
- **T values** across the four test seasons, with the 2026/27 value in brackets: LaLiga 1.18–1.29 (1.28), Ligue 1 1.19–1.31 (1.17), Premier League 1.10–1.15 (1.11), Bundesliga 0.98–1.09 (1.10) and Serie A 0.99–1.19 (1.20).
- **Gain:** log loss improves in all five leagues, but only slightly: 0.0055 per match in LaLiga, 0.0024 in Serie A, 0.0010 in the Premier League and 0.0006 in the Bundesliga and Ligue 1. It improves 14 of 20 league-seasons.
- **What it doesn't change:** it closes little of the gap to the market and leaves the regression coefficients almost unchanged.
- **Where it lives:** the recalibrated probabilities are the headline xG numbers. A 2026/27 temperature fitted on every finished season is saved in `output/<league>/xg_temperatures.csv`.

Details: [docs/xg_recalibration.md](docs/xg_recalibration.md).

### Calibration (LaLiga shown; every league's chart is in `docs/calibration_<league>.png`)

![Calibration](docs/calibration_laliga.png)

All sources are reasonably calibrated. In the top bin they all under-predict, the market included, so it looks like favourites simply won a little more often in this period rather than a model-specific flaw.

### Luck table, 2026/27 so far ([R/luck_table.R](R/luck_table.R))

Expected points (xPts) for a match treat each side's goals as Poisson with mean equal to its xG in that match, run through the xG model's scoreline matrix, then take 3·P(win) + P(draw). The table reports official points (after deductions) next to on-pitch points, and luck is measured on-pitch. Charts are in `docs/luck_table_<league>.png`, and every season is in `output/<league>/luck_table.csv`.

![Luck table](docs/luck_table_laliga.png)

### Season simulations, as of 24 Dec 2026 ([R/update_season_sim.R](R/update_season_sim.R))

- **Setup:** 10,000 simulations of each league's remaining fixtures using current xG-model ratings. In the "with uncertainty" runs, each simulation draws its ratings from the fit's Laplace covariance instead of using fixed point estimates.
- **Format and deductions:** relegation cut-offs come from `data/league_formats.csv`, and deductions in force (Marseille −1) are in the starting table.
- **Relegation columns:** "Relegation" is the direct places. In the Bundesliga and Ligue 1 the 16th-place play-off is reported separately and not simulated.

**Title, top 3 (with uncertainty / fixed ratings):**

| League | 1st | 2nd | 3rd |
|---|---|---|---|
| LaLiga | Barcelona 91.0% / 91.8% | Real Madrid 8.8% / 8.1% | Atlético Madrid 0.1% / 0.1% |
| Premier League | Arsenal 73.0% / 75.9% | Manchester City 15.3% / 14.6% | Liverpool 5.1% / 4.2% |
| Bundesliga | Bayern München 70.9% / 73.8% | Bayer Leverkusen 17.0% / 16.0% | Borussia Dortmund 6.9% / 6.4% |
| Serie A | Inter 63.0% / 65.4% | Lazio 11.1% / 10.7% | Roma 10.7% / 10.8% |
| Ligue 1 | Paris Saint-Germain 98.3% / 99.1% | Marseille 0.5% / 0.3% | Monaco 0.3% / 0.2% |

**Direct relegation, bottom 4 (with uncertainty / fixed ratings):**

| League | 1 | 2 | 3 | 4 |
|---|---|---|---|---|
| LaLiga | Málaga 95.8% / 97.9% | Elche 53.4% / 54.4% | Levante 43.8% / 44.7% | Getafe 41.1% / 42.5% |
| Premier League | Ipswich Town 87.8% / 91.1% | Coventry City 59.3% / 62.6% | Sunderland 36.3% / 35.4% | Crystal Palace 34.6% / 34.6% |
| Bundesliga | Union Berlin 68.8% / 72.5% | Mönchengladbach 57.1% / 59.8% | Schalke 04 46.0% / 46.2% | Paderborn 14.7% / 11.3% |
| Serie A | Parma 80.0% / 82.6% | Lecce 60.9% / 62.0% | Udinese 47.7% / 48.7% | Venezia 36.2% / 36.0% |
| Ligue 1 | Angers 72.2% / 74.7% | Le Havre 64.1% / 67.4% | Auxerre 42.9% / 43.2% | Troyes 9.5% / 6.8% |

Rating uncertainty pulls the extremes in by 1–3 points (for example Ipswich 91.1% → 87.8%) and lifts long shots such as Paderborn and Troyes. That is the intended effect: the fixed version treats estimated ratings as known.

![Season simulation](docs/season_sim_laliga.png)

**Were past sims overconfident?** Re-running the sim from 23 December of each season 2022/23–2025/26 in all five leagues (386 team-seasons) found no sign of it. All 45 outcomes priced above 90% happened, and none of the 695 priced below 1% did. Brier skill against a base-rate guess was 0.73 for the title, 0.67 for the top 4 and 0.54 for relegation, with Serie A relegation the weakest (0.34). Details are in [docs/sim_backtest.md](docs/sim_backtest.md).

## Limits

- **Benchmark quality varies.** In every league, Pinnacle's close is missing for 45–51% of 2025/26 (153–192 matches) and all of 2026/27, so those matches use the market average, which is a softer benchmark. The market still won.
- **Proportional no-vig** ignores the favourite-longshot bias in how bookmakers spread their margin.
- **Untuned settings.** The decay rate, ridge strength and two-year window were set in advance and shared by all leagues. Tuning them on earlier seasons might help a little, but tuning them on the test seasons would overstate performance.
- **xG depends on PitchAPI's xG model**, which isn't documented.
- **2026/27 has more shots, and the rise is real.** Matches average 28.5 shots so far, against 25.2 in 2025/26, and xG is up from 2.83 to 3.14. PitchAPI didn't change its counting: its totals still match football-data.co.uk's official shot counts (ratio 1.002), which rose by the same amount. The models haven't been adjusted for the higher-scoring season beyond their usual refitting.
- **Team strength only.** There are no lineups, injuries, rest days or managerial changes, which is much of what the market knows.
- **Season sim simplifications:** ratings are frozen for the rest of the season, ties break on goal difference then goals scored (several leagues use head-to-head first), relegation play-offs are not simulated, and future deductions are not predicted.
- **No rating drift.** Frozen ratings could make the sim overconfident, which drift (ratings that random-walk through the simulated season) would correct. The sim backtest from 23 December over 386 team-seasons showed no overconfidence, so drift wasn't added. It remains untested for runs earlier in the season.
- **Free-tier access to old seasons** worked at build time, but PitchAPI's docs say it shouldn't, so it may not last.
- **Four test seasons per league:** 1,200–1,500 matches per league is enough to separate the market from the models, but not enough to say firmly whether xG beats goals in any single league.

## How to run

Requirements:
- R 4.5+ with `httr2 jsonlite dplyr tidyr readr purrr ggplot2 DBI duckdb MASS testthat`.
- A PitchAPI key in your **user-level** `.Renviron` as `PITCH_API_KEY` (never inside this project).
- The football-data.co.uk files saved locally, as described in [Data sources and terms](#data-sources-and-terms).

```sh
Rscript R/snapshot.R laliga          # download + tidy tables (cached; stops at 12,000 calls/day and resumes next run)
Rscript R/snapshot.R laliga 20       # test run: at most 20 new API calls (0 = rebuild from cache only)
Rscript R/data_store.R laliga        # load DuckDB + data checks (fails loudly)
Rscript R/backtest.R laliga          # walk-forward test + calibration/log-loss charts
Rscript R/luck_table.R laliga        # points vs xPts
Rscript R/update_season_sim.R laliga # weekly season simulation
Rscript R/run_all.R laliga           # all of the above in order
Rscript R/recalibrate_xg.R           # raw vs recalibrated xG summary, all five leagues
Rscript R/compare_leagues.R          # cross-league tables and gap chart
Rscript R/sim_backtest.R             # season-sim backtest, all five leagues
Rscript tests/test_models.R          # unit tests for the model maths
```

League keys: `laliga`, `premier_league`, `bundesliga`, `serie_a`, `ligue_1`. To add a league:
1. Add its row to `leagues` in `R/config.R`.
2. Add its seasons to `data/league_formats.csv`.
3. Run `R/suggest_team_map.R <league>` and review the suggestions before copying them into `data/team_name_map.csv`.


## Layout

```
R/config.R             league table, seasons, paths, call cap, league_format()
R/pitchapi_client.R    cached API client + daily call counter
R/snapshot.R           download, tidy tables, shot de-duplication, odds join
R/data_store.R         DuckDB schema, load, checks
R/models.R             Dixon-Coles (goals and xG)
R/backtest.R           walk-forward test vs market, incl. xG sharpness recalibration
R/compare_leagues.R    cross-league comparison
R/luck_table.R         points vs xPts
R/update_season_sim.R  Monte Carlo season simulation
R/sim_backtest.R       backtest of the season sim from 23 December
R/recalibrate_xg.R     raw vs recalibrated xG report
R/xg_diagnostic.R      Serie A xG data check
R/deductions.R         points deductions as of a date
R/suggest_team_map.R   team-name match suggestions (reviewed by hand)
data/                  team map, league formats, deductions, processed tables
docs/                  charts, schema and write-ups
output/<league>/       result CSVs
```

## Reference

Dixon, M. J. and Coles, S. G. (1997). Modelling association football scores and inefficiencies in the football betting market. *Journal of the Royal Statistical Society: Series C*, 46(2), 265–280.
