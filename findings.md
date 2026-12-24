# Findings

What the soccer match and season model found across LaLiga, the Premier League, the Bundesliga, Serie A and Ligue 1. The test seasons are 2022/23 to 2025/26 (about 7,100 matches), and every prediction was made walk-forward, using only matches played before it. Method and full tables: [README.md](README.md).

"Log loss" is the score used throughout: the average of −log(probability given to what actually happened). Lower is better. A blind 1/3-each guess scores 1.099. Differences of 0.01 per match are meaningful here.

## Key results

**1. The closing betting market beats both models in every league.**
- Market log loss is 0.959–0.978 per league.
- The best model trails it by 0.012 (LaLiga) to 0.022 (Ligue 1) and 0.023 (Serie A).
- The market won 18 of 20 league-seasons outright. The other two were single-season near-ties (within 0.0011).
- The closing line already prices in team news, injuries and lineups, which a model of team strength alone can't see. Nothing here supports a betting edge.

**2. Rating teams on expected goals (xG) beats rating them on goals, except in Serie A.**
- Like for like (raw xG model vs goals model), xG scores 0.005–0.009 better per match in LaLiga, the Premier League and the Bundesliga. After sharpening (result 3), the margin grows to 0.008–0.010.
- In Ligue 1 the two tie (raw xG 1.001 vs goals 1.002).
- In Serie A the goals model is better (0.990 vs 0.995 for raw xG; 0.992 after sharpening), within noise.
- A model-free check, run for LaLiga, the Premier League and Serie A, agrees.
  - In Serie A, a team's goal difference over its first 19 games predicted its later points as well as its xG difference did (mean correlation 0.77 vs 0.76).
  - In LaLiga and the Premier League, xG difference did better.
- Serie A's shot data checked out as complete and consistent, so this is a property of the league in these seasons, not a data fault.

**3. Sharpening the xG model's probabilities helps, but only slightly.**
- The raw xG model is too cautious: its favourites should be more favoured.
- Each probability was raised to a power fitted on earlier seasons only, then renormalised. Across the four test seasons the power ranged as follows (power for 2026/27 in brackets):

  | League | Power, test seasons | 2026/27 |
  |---|---|---|
  | LaLiga | 1.18–1.29 | 1.28 |
  | Ligue 1 | 1.19–1.31 | 1.17 |
  | Premier League | 1.10–1.15 | 1.11 |
  | Bundesliga | 0.98–1.09 | 1.10 |
  | Serie A | 0.99–1.19 | 1.20 |
- That improved log loss in every league (0.0006–0.0055 per match) and in 14 of 20 league-seasons. The sharpened version is now the headline xG model.
- It closed little of the gap to the market.

**4. In Serie A, the xG model's disagreements with the market point the wrong way.**
- We regressed each result on both the market's probability and the model's. In Serie A, the xG model gets a coefficient of −0.48 [95% CI −0.86, −0.10], and it stays negative after sharpening.
- In plain terms: when the xG model rates a Serie A side higher than the closing line does, that side does slightly *worse* than the market alone predicts. The best combined forecast is "the market, nudged away from the model".
- The goals model's coefficient is negative in all five leagues, but clearly below zero only in the Bundesliga (−0.36 [−0.67, −0.02]).
- These models' disagreements with the market are not useful. They are not a signal either: only 2 of 10 intervals exclude zero.
- A plausible but untested cause: the market prices things these ratings miss, such as finishing and goalkeeping quality.

**5. The closing line is hardest to get close to in Serie A and Ligue 1.**
- The best model there is still 0.022–0.023 per match behind the market, against 0.012 in LaLiga and 0.016–0.019 in the Premier League and Bundesliga.
- Ligue 1 is also the least predictable league for everyone: the market itself scores 0.978, against 0.959–0.969 elsewhere.
- The intervals overlap, so this ranking is suggestive rather than firm.

**6. The season simulation's odds have been well calibrated, not overconfident.**
- We re-ran the sim from 23 December of each season, 2022/23–2025/26, in all five leagues: 386 team-seasons.
- All 45 outcomes it priced above 90% happened, and none of the 695 it priced below 1% did. Mid-range odds came true at about the stated rate, if anything slightly more often.
- Against a base-rate guess, its Brier skill was 0.73 for the title, 0.67 for the top 4 and 0.54 for relegation.
- Because it showed no overconfidence, rating drift was not added. Serie A relegation is the weak spot (skill 0.34), with four relegations from under 15%.

**7. This season (2026/27): Lazio lead Serie A, but the model doesn't believe it.**
- After 16 games Lazio have 42 points, 17.6 more than their expected points from the chances they created and allowed (24.4). That is the biggest overperformance in any of the five leagues.
- Fiorentina have the biggest shortfall: 12 points against 24.8 expected.
- So the simulation (24 Dec 2026) makes Inter, 5 points behind on 37, title favourites at 63%, with Lazio on 11%.
- Elsewhere: Barcelona 91%, Paris Saint-Germain 98%, Arsenal 73%, Bayern München 71%.
- At the bottom: Málaga go down in 96% of runs, Ipswich Town 88% and Parma 80%.

## Limits

- **Team strength only.** No lineups, injuries, rest days or managerial changes: much of what the market knows.
- **Four test seasons per league.** About 1,200–1,500 matches per league is enough to separate the market from the models, but not to say firmly whether xG beats goals in any single league.
- **A softer benchmark in recent seasons.** Pinnacle's closing prices are missing for 45–51% of 2025/26 matches in every league, and for all of 2026/27, so those matches use the market average.
- **xG is PitchAPI's model,** which isn't documented.
- **Settings were fixed in advance** (time decay, ridge penalty, two-year window), not tuned.
- **Season sim simplifications:**
  - Ratings are frozen.
  - Ties break on goal difference, not head-to-head.
  - Relegation play-offs and future points deductions are not modelled.
  - The calibration test can't tell a true 0.1% from an overconfident 0.1%.
- **Small samples for the subtler findings.** The Serie A and Bundesliga coefficient results rest on single intervals that only just exclude zero.
