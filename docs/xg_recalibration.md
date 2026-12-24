# Sharpness recalibration of the xG model

**Question.** The xG model's match probabilities are flatter than the closing market's in every league. Does sharpening them, using only past seasons to decide how much, improve the walk-forward results, and does it change the market-regression coefficient?

**Answer.**
- Sharpening helps a little in all five leagues: log loss improves by 0.0006–0.0055 per match.
- It does not close the gap to the market.
- Serie A's negative regression coefficient is unchanged, so that coefficient was not caused by flatness (correction noted in [serie_a_xg_check.md](serie_a_xg_check.md)).
- **The recalibrated xG model is now the headline xG model** in every results table. The raw xG model and the goals model are kept alongside it.

Code: the recalibration runs inside `R/backtest.R` (section "Sharpness recalibration"), which scores it as its own source, `xG model (recalibrated)`. `R/recalibrate_xg.R` collects the results. Outputs: `output/<league>/xg_temperatures.csv`, `output/<league>/xg_recalibration_by_season.csv` and `output/xg_recalibration_summary.csv`. Cached data only.

## Method

- **Temperature scaling.** Raise each of the three probabilities to a power T, then renormalise: p′ₖ = pₖᵀ / Σⱼ pⱼᵀ. T = 1 leaves them unchanged and T > 1 sharpens. There is one T per league per test season, chosen to minimise log loss.
- **Walk-forward.** The T for season S is fitted only on xG-model predictions from seasons before S.
  - For 2022/23 that is 2021/22. Those 2021/22 predictions are made walk-forward too, from 12 October 2021 onward (about 240–310 matches), so each team has some in-season data.
  - Later seasons add each finished backtest season to the calibration set.
  - A 2026/27 temperature, fitted on every finished season, is saved for live use.
- **What is compared:** the same matches per league as the main backtest. The regression is `outcome ~ logit(market) + logit(model)`, with 95% intervals from a bootstrap over weekly blocks.

## Results, 2022/23–2025/26

| League | Model | Log loss | Brier | Coefficient on logit(model) [95% CI] | T by season | T for 2026/27 |
|---|---|---|---|---|---|---|
| LaLiga | xG model (raw) | 0.976 | 0.580 | 0.16 [−0.23, 0.58] | | |
| | xG model, recalibrated | **0.971** | **0.576** | 0.13 [−0.18, 0.47] | 1.18 / 1.25 / 1.29 / 1.27 | 1.28 |
| | Market (closing) | 0.959 | 0.569 | | | |
| Premier League | xG model (raw) | 0.978 | 0.581 | 0.07 [−0.26, 0.39] | | |
| | xG model, recalibrated | **0.977** | **0.581** | 0.05 [−0.23, 0.33] | 1.10 / 1.12 / 1.15 / 1.13 | 1.11 |
| | Market (closing) | 0.960 | 0.570 | | | |
| Bundesliga | xG model (raw) | 0.989 | 0.589 | −0.26 [−0.68, 0.22] | | |
| | xG model, recalibrated | **0.988** | **0.588** | −0.25 [−0.64, 0.22] | 0.98 / 1.08 / 1.09 / 1.08 | 1.10 |
| | Market (closing) | 0.969 | 0.576 | | | |
| Serie A | xG model (raw) | 0.995 | 0.594 | −0.49 [−0.89, −0.07] | | |
| | xG model, recalibrated | **0.992** | **0.593** | −0.48 [−0.86, −0.10] | 0.99 / 1.04 / 1.12 / 1.19 | 1.20 |
| | Market (closing) | 0.967 | 0.577 | | | |
| Ligue 1 | xG model (raw) | 1.001 | 0.598 | −0.14 [−0.51, 0.22] | | |
| | xG model, recalibrated | **1.001** | **0.598** | −0.14 [−0.43, 0.16] | 1.29 / 1.31 / 1.19 / 1.21 | 1.17 |
| | Market (closing) | 0.978 | 0.583 | | | |

Overall log loss gains, raw → recalibrated: LaLiga −0.0055, Serie A −0.0024, Premier League −0.0010, Ligue 1 −0.0006, Bundesliga −0.0006.

### By season (log loss)

| League | Season | T | Calibration matches | xG model (raw) | Recalibrated | Market |
|---|---|---|---|---|---|---|
| LaLiga | 2022/23 | 1.18 | 302 | 0.9802 | 0.9754 | 0.9759 |
| | 2023/24 | 1.25 | 682 | 0.9704 | 0.9623 | 0.9498 |
| | 2024/25 | 1.29 | 1,061 | 0.9747 | 0.9715 | 0.9463 |
| | 2025/26 | 1.27 | 1,441 | 0.9798 | 0.9740 | 0.9650 |
| Premier League | 2022/23 | 1.10 | 310 | 0.9734 | 0.9719 | 0.9622 |
| | 2023/24 | 1.12 | 690 | 0.9346 | 0.9310 | 0.8995 |
| | 2024/25 | 1.15 | 1,070 | 0.9723 | 0.9720 | 0.9664 |
| | 2025/26 | 1.13 | 1,450 | 1.0301 | 1.0314 | 1.0139 |
| Bundesliga | 2022/23 | 0.98 | 243 | 0.9952 | 0.9958 | 0.9963 |
| | 2023/24 | 1.08 | 549 | 0.9782 | 0.9772 | 0.9442 |
| | 2024/25 | 1.09 | 855 | 1.0008 | 1.0010 | 0.9856 |
| | 2025/26 | 1.08 | 1,160 | 0.9799 | 0.9779 | 0.9503 |
| Serie A | 2022/23 | 0.99 | 310 | 1.0030 | 1.0031 | 0.9753 |
| | 2023/24 | 1.04 | 690 | 0.9883 | 0.9868 | 0.9639 |
| | 2024/25 | 1.12 | 1,070 | 0.9806 | 0.9751 | 0.9513 |
| | 2025/26 | 1.19 | 1,450 | 1.0069 | 1.0040 | 0.9777 |
| Ligue 1 | 2022/23 | 1.29 | 291 | 0.9992 | 0.9933 | 0.9692 |
| | 2023/24 | 1.31 | 671 | 1.0377 | 1.0449 | 1.0143 |
| | 2024/25 | 1.19 | 977 | 0.9765 | 0.9723 | 0.9550 |
| | 2025/26 | 1.21 | 1,283 | 0.9930 | 0.9949 | 0.9774 |

## Reading it

- **The xG model is too flat everywhere.** T settles at about 1.25–1.3 in LaLiga, 1.2 in Ligue 1 and Serie A, and 1.1 in the Premier League and Bundesliga. Every value above 1 means "be more confident". This fits the ridge penalty and the one-year decay pulling ratings toward average.
- **The gain is real but small, and not every season.** Recalibration improves log loss in 14 of 20 league-seasons.
  - Most of the misses are tiny (up to 0.002). The biggest is Ligue 1 2023/24 (+0.007): sharpening made a surprising season worse.
  - Overall it helps in every league, from 0.0006 (Bundesliga, Ligue 1) to 0.0055 (LaLiga).
- **The market is still clearly better** in every league overall. The exceptions are single seasons: in LaLiga 2022/23 and Bundesliga 2022/23 the model and market are within 0.001, which is noise, not an edge.
- **The regression coefficients barely move,** because the regression can already rescale logit(model) linearly. Sharpening mostly changes the model's own log loss and Brier, not what it adds to the market. Serie A's negative coefficient survives recalibration, so it reflects which way the xG model leans, not how flat it is.
- **The season sim is unaffected:** it samples scorelines from expected goals, not from these outcome probabilities.
