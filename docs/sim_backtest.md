# Season-sim backtest: are the 23 December odds overconfident?

**Question.** On 23 December of each season from 2022/23 to 2025/26, what would the season sim have said about the title, top 4 and relegation, and how did that compare with what happened? This covers all five leagues: 20 league-seasons, 386 team-seasons.

**Verdict: no sign of overconfidence.** Events the sim called near-certain all happened, and events it called near-impossible never did. Mid-range probabilities came true at about the stated rate, if anything slightly more often than predicted. Adding rating uncertainty made essentially no difference. The sample can rule out gross overconfidence, but not overconfidence of a few percentage points in the tails.

Script: `R/sim_backtest.R`. Outputs: `output/sim_backtest/` (`team_probs.csv`, `brier.csv`, `calibration.csv`). Cached data only.

## Method

- **Frozen as of 23 December.** Only matches played before 23 December count, both for fitting the xG-model ratings and for the current table. Everything on or after that date is simulated (10,000 runs).
- **Two versions:** *fixed ratings* (point estimates) and *with rating uncertainty* (ratings redrawn in each run from the fit's covariance, as in the live sim).
- **Cut-offs per season** come from `data/league_formats.csv`.
  - Ligue 1 had 20 clubs and 4 relegated (no play-off) in 2022/23, then 18 clubs with 2 down plus a 16th-place play-off from 2023/24.
  - The Bundesliga has 18 clubs, 2 down and a 16th-place play-off.
  - The other three have 20 clubs and 3 down.
  - "Relegation" here means the **direct** places only. Finishing in the play-off place is recorded (`in_playoff_place`), but it isn't scored, because whether that team went down depends on a play-off against a second-tier side, which the sim doesn't model.
- **Outcome = the official final table:** results plus every points deduction in `data/point_deductions.csv`, ranked by points, then goal difference, then goals scored.
  - Serie A 2022/23's tiebreak play-off decides Verona over Spezia.
  - The Bundesliga 2024/25 Union Berlin v Bochum result counts as awarded (0–2).
  - **Deductions known by 23 December** are in the sim's starting table: Everton's −10 (17 Nov 2023) and Montpellier's −1 (25 Oct 2023). **Later ones** are only in the final table: Juventus's −10 (decided Jan–May 2023), Everton's net +2 from the appeal and second case, and Nottingham Forest's −4 (Mar 2024). The sim never predicts future deductions.
  - **Effect on outcomes:** only Juventus 2022/23 crosses a line. On the pitch they were 4th; officially 7th, which moved Milan into the top 4.
- **Small look-ahead:** the Union Berlin v Bochum award was decided in January 2025. On 23 December 2024 the result still stood at 1–1, but the backtest uses the awarded 0–2. That moves 2 points to Bochum and takes 1 from Union, and changes no outcome.
- **Head-to-head tiebreaks are not applied.** Points ties at an outcome line: LaLiga 2024/25 4th/5th (Athletic Club and Villarreal, 70 points) and LaLiga 2025/26 17th/18th (Mallorca and Levante, 42 points). The ordering there is by goal difference and may differ from the official table.
- **Brier score** = mean over teams of (p − outcome)². It is compared with a **baseline** that always predicts that league-season's base rate: 1/n for the title, 4/n for the top 4, and relegated/n for relegation. Brier skill = 1 − Brier / baseline.

## Results

### Brier score (386 team-seasons per row)

| Outcome | Events | Brier, fixed ratings | Brier, with uncertainty | Baseline | Skill (with uncertainty) |
|---|---|---|---|---|---|
| Title | 20 | 0.0130 | 0.0132 | 0.0491 | 0.73 |
| Top 4 | 80 | 0.0548 | 0.0547 | 0.1642 | 0.67 |
| Relegation (direct) | 54 | 0.0549 | 0.0554 | 0.1198 | 0.54 |

### By league (with rating uncertainty)

| League | Brier skill: title | Top 4 | Relegation | Relegations |
|---|---|---|---|---|
| LaLiga | 0.70 | 0.88 | 0.61 | 12 |
| Premier League | 0.71 | 0.62 | 0.65 | 12 |
| Bundesliga | 0.65 | 0.67 | 0.61 | 8 |
| Serie A | 0.63 | 0.58 | **0.34** | 12 |
| Ligue 1 | 0.97 | 0.59 | 0.51 | 10 |

- The two versions are within 0.0006 of each other on every outcome.
- Relegation is the hardest to call from December. The bottom half is closer together, and promoted sides are rated with the least data.
- **Serie A relegation stands out:** its skill is about half the other leagues'. Each league has only 4 seasons, though.
- Ligue 1's near-perfect title score is just PSG: 82–92% on 23 December in all four seasons, and they won all four.

The "expected events" total (the sum of probabilities) always equals the number of events, for example 20 titles. Every simulated season has exactly one champion, four top-4 teams and a fixed number relegated, so that total says nothing about calibration. The bins below do.

### Calibration (title, top 4 and relegation pooled, with rating uncertainty)

| Predicted | Team-outcomes | Mean predicted | Observed rate | Expected events | Observed events |
|---|---|---|---|---|---|
| < 1% | 695 | 0.07% | 0% | 0.5 | 0 |
| 1–10% | 172 | 4.3% | 2.3% | 7.3 | 4 |
| 10–30% | 100 | 19.1% | 15.0% | 19.1 | 15 |
| 30–70% | 107 | 48.4% | 53.3% | 51.8 | 57 |
| 70–90% | 39 | 81.2% | 84.6% | 31.7 | 33 |
| 90–99% | 26 | 94.9% | 100% | 24.7 | 26 |
| ≥ 99% | 19 | 99.7% | 100% | 18.9 | 19 |

The fixed-ratings table is almost identical (`calibration.csv`).

- **Overconfidence would look like** "near-certain" events failing and "near-impossible" ones happening. Neither occurred: 0 of 695 sub-1% outcomes happened, and all 45 outcomes above 90% happened.
- **If anything, the sim is slightly *under*-confident.** Outcomes priced below 30% happened 19 times against 26.9 expected. Outcomes above 70% happened 78 times against 75.3 expected. This is close to noise for these counts.
- **Limit of the test:** with 695 outcomes priced at about 0.07% each, the sim expects 0.5 events. Seeing 0 is consistent with the sim being right, but also with a true rate several times higher: even with 0 observed, a 95% upper bound on the rate is about 0.4%. This test can't tell a well-calibrated 0.1% from a too-confident 0.1%.

### Biggest surprises (happened despite < 15%)

| League | Season | Team | Outcome | P on 23 Dec |
|---|---|---|---|---|
| Premier League | 2025/26 | Manchester United | Top 4 | 8.1% |
| Serie A | 2025/26 | Cremonese | Relegation | 8.8% |
| Serie A | 2023/24 | Frosinone | Relegation | 9.2% |
| Premier League | 2022/23 | Leicester City | Relegation | 9.7% |
| Serie A | 2025/26 | Como | Top 4 | 12.0% |
| Serie A | 2023/24 | Sassuolo | Relegation | 12.7% |
| Serie A | 2024/25 | Empoli | Relegation | 13.6% |

- Seven outcomes below 15% happened, none of them in the Bundesliga or Ligue 1.
- Five of the seven are Serie A, four of them relegations. That fits Serie A having the weakest relegation skill above, and Serie A being where xG ratings carried the least extra signal (see [serie_a_xg_check.md](serie_a_xg_check.md)).
- It's a pattern to watch, not a conclusion.

### Title favourites on 23 December

On 23 December, the eventual champion's title probability averaged 61% in LaLiga and the Premier League, 58% in Serie A, 74% in the Bundesliga and 87% in Ligue 1. Four champions won from below 35%: Bayer Leverkusen 2023/24 (18%), Napoli 2024/25 (19%), Manchester City 2023/24 (31%) and Barcelona 2024/25 (32%). For the title alone, the calibration bins are the fairer test, because this list shows only the winners and not the favourites who lost.

## Implications for the live sim

- The 23 December odds have been reasonably calibrated in all five leagues, so there's no case yet for adding rating drift to fix overconfidence. Drift could still matter for runs earlier in the season, when less data is in. That is untested here.
- Rating uncertainty (the Laplace draws) neither helped nor hurt. It is cheap and principled, so it stays in the live sim.
- **Caveats:** 20 league-seasons; future deductions not predicted; no head-to-head rules; play-offs not simulated; xG-model ratings only.
