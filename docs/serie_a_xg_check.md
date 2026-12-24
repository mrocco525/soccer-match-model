# Serie A xG check: data issue or real finding?

**Question.** In the 2022/23–2025/26 walk-forward test, Serie A is the only league so far where the xG model scores worse than the goals model (log loss 0.995 vs 0.990). Its coefficient in the market regression is also negative: −0.49, 95% CI [−0.89, −0.07]. Is something wrong with the Serie A shot data, or is this real?

**Verdict: not a data issue.** Serie A's shot and xG data look as complete and consistent as LaLiga's and the Premier League's. The xG model's shortfall in Serie A is small and within noise, though it shows up in every season. The negative regression coefficient is a real, if modest, finding: where the Serie A xG model disagrees with the closing line, results lean further toward the market's side. (An earlier version of this note blamed the model's flatness; the recalibration test below disproved that.) One cross-league data quirk did turn up (own goals logged as shots), and it does not affect xG.

Everything below uses cached data only, from `R/xg_diagnostic.R` (outputs in `output/xg_diagnostic/`) and the backtest outputs.

## 1. Data completeness and volume

Per match, both teams combined, league matches only:

| League | Season | Shots | xG | Goals | Goals / xG |
|---|---|---|---|---|---|
| LaLiga | 2021/22 | 23.6 | 2.49 | 2.50 | 1.00 |
| | 2022/23 | 24.6 | 2.66 | 2.51 | 0.94 |
| | 2023/24 | 24.5 | 2.66 | 2.65 | 1.00 |
| | 2024/25 | 23.8 | 2.64 | 2.62 | 0.99 |
| | 2025/26 | 25.0 | 2.74 | 2.69 | 0.99 |
| Premier League | 2021/22 | 25.7 | 2.78 | 2.82 | 1.01 |
| | 2022/23 | 25.4 | 2.92 | 2.85 | 0.98 |
| | 2023/24 | 27.7 | 3.19 | 3.28 | 1.03 |
| | 2024/25 | 26.0 | 2.92 | 2.93 | 1.01 |
| | 2025/26 | 25.1 | 2.83 | 2.75 | 0.97 |
| **Serie A** | 2021/22 | 26.2 | 2.75 | 2.87 | 1.04 |
| | 2022/23 | 25.5 | 2.60 | 2.56 | 0.99 |
| | 2023/24 | 25.6 | 2.55 | 2.61 | 1.02 |
| | 2024/25 | 24.3 | 2.48 | 2.56 | 1.03 |
| | 2025/26 | 24.7 | 2.56 | 2.43 | 0.95 |

- **No missing shot data.** Every played match in all three leagues has a shots response (0 matches missing). Only 0–1 team-matches per season have zero shots, which is plausible, and it happens at the same rate in every league.
- **xG matches goals.** Goals/xG stays within 0.94–1.04 in every league-season, so Serie A's xG is neither inflated nor deflated.
- **No season looks like a feed change.** Shots per match move by at most about 2 between seasons in each league, with no break.
- **No broken values.** No shot has missing xG or xG above 1.
- Serie A's xG per shot is slightly lower (0.100–0.105, against 0.106–0.115 elsewhere). That is a style difference (more low-quality shots), not missing data.

## 2. Penalties

| League | Penalties (2021/22–2025/26) | xG per penalty | Conversion |
|---|---|---|---|
| LaLiga | 618 | 0.79 | 0.72–0.82 by season |
| Premier League | 484 | 0.79 | 0.75–0.90 |
| Serie A | 591 | 0.79 | 0.76–0.79 |

Penalties carry a fixed xG of 0.79 in every league and are tagged `situation = Penalty` the same way. Serie A has the most penalties per match (0.27–0.37), which adds xG that is close to a coin flip on the scoreline. Both models see the same goals, though, so penalties can't explain a gap between them.

## 3. Own goals: a cross-league quirk, now flagged

Each league-season had 20–45 team-matches where the shots feed showed more "Goal" shots than the team actually scored. These turned out to be **own goals**. The feed logs them as a `Goal` by the *defending* player's team, struck from that team's own half (mostly x < 10, all under 50, on a 0–105 pitch), with xG = 0 and no xGOT.

- **Effect on the models: none.** Their xG is 0, so team xG totals are unchanged.
- **Effect on shot counts:** the conceding team got one extra shot per own goal, about 0.07 shots per match.
- **Fix:** `R/snapshot.R` now sets `is_own_goal` and leaves own goals out of team shot counts. The LaLiga tables are rebuilt. The Premier League and Serie A rebuild was stopped when the machine ran low on memory and still needs a rerun; the diagnostic applies the same rule itself in the meantime.
- **Leftovers:** after crediting own goals to the right side, 0–7 goals per league-season still don't match a shot. Each is paired with an extra goal shot, so these are almost certainly own goals that the rule misses (struck from x ≥ 50, or with xGOT present). This is negligible.

## 4. Is the xG model really worse in Serie A?

**Size and noise.** Per match, xG-model log loss minus goals-model log loss, with a 95% interval from a bootstrap over weekly blocks:

| League | xG − goals | 95% CI |
|---|---|---|
| LaLiga | −0.0048 | [−0.0127, +0.0030] |
| Premier League | −0.0092 | [−0.0171, −0.0015] |
| Serie A | **+0.0046** | [−0.0029, +0.0124] |

Serie A's gap is about the same size as LaLiga's gap in the other direction, and its interval includes 0. The xG model was worse in all four Serie A seasons (by 0.001 to 0.011), so the direction is consistent, but the size is small.

**Independent check (no model involved).** Within each season, take each team's goal difference and xG difference per match over its first 19 games, and correlate each with points per match over the rest of the season:

| League | Mean r: goal difference → later points | Mean r: xG difference → later points | Seasons xG wins |
|---|---|---|---|
| LaLiga | 0.675 | **0.737** | 3 of 5 |
| Premier League | 0.702 | **0.755** | 4 of 5 |
| Serie A | **0.773** | 0.755 | 1 of 5 |

In LaLiga and the Premier League, early xG predicts later results better than early goals do, which is the usual finding. In Serie A it doesn't: goal difference was already as informative as xG difference. That matches the backtest, so the Serie A result looks like a real (if small) property of the league over these seasons, not a modelling bug.

**Why the regression coefficient is negative.** Compared with the market, the xG model's predictions are flatter in every league. The spread of P(home) − P(away) is 0.27 for the xG model against 0.34 for the market in Serie A (0.26 vs 0.32 in LaLiga, 0.31 vs 0.37 in the Premier League). In Serie A the xG model is also the most closely aligned with the market of any model-league pair (r = 0.94). **Correction.** I first argued that this flatness explains the −0.49. That was wrong. The regression works on logit(model), so it can already rescale a flat model; flatness alone would give a large positive coefficient, not a negative one. The recalibration test ([xg_recalibration.md](xg_recalibration.md)) confirms it: after sharpening the xG model, the coefficient is still −0.48 [−0.86, −0.10].

**What the negative coefficient does mean.** Holding the market fixed, the xG model's *disagreements* with the market point the wrong way in Serie A. Where the xG model rates a side higher than the closing line does, that side does slightly worse than the market alone predicts. The best combination is "the market, pushed a little away from the xG model". One plausible cause, a hypothesis not tested here: in Serie A the market prices things that xG ratings miss, such as finishing and goalkeeping quality, or tactical styles that concede many low-quality chances. That would fit the split-half result above, where goal difference carried as much signal as xG difference.

## What this means

- No data fix is needed beyond the own-goal flag, which doesn't change the xG models.
- The README should describe Serie A as "xG gave no edge over goals", not "xG was worse", because the gap is within noise.
- **Sharpness recalibration: done, small gain.** Each league's temperature was fitted on earlier seasons only. It improves the xG model's log loss by 0.001–0.005 in all three leagues but doesn't change the Serie A coefficient. See [xg_recalibration.md](xg_recalibration.md).
