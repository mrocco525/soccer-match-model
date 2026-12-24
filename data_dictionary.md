# Data dictionary

The processed tables live in `data/processed/<league>/` (league = `laliga`, `premier_league`, `bundesliga`, `serie_a`, `ligue_1`). They are built by `R/snapshot.R` from PitchAPI and football-data.co.uk and loaded into DuckDB by `R/data_store.R` (types and keys: [docs/schema.md](docs/schema.md)). Seasons are written as `2021/2022`.

## matches.csv: one row per fixture, played or not

| Column | Meaning |
|---|---|
| league | league key, e.g. `laliga` |
| season | season, e.g. `2026/2027` |
| match_id | PitchAPI match id (`m_...`); unique within a league |
| date | match date (PitchAPI, UTC) |
| time_utc | kickoff time, ISO 8601 UTC |
| status | PitchAPI status: `finished`, `upcoming`, ... |
| home_team_id, away_team_id | PitchAPI team ids (`t_...`) |
| home_team, away_team | PitchAPI team names (UTF-8, with accents) |
| home_goals, away_goals | final score; empty until played |
| is_played | TRUE when finished and both scores are present |
| is_league_match | FALSE for extra fixtures between the same home/away pair in a season, such as Serie A 2022/23's relegation play-off. Odds joins, models, luck tables and sims use league matches only |

## shots.csv: one row per shot in a played match

| Column | Meaning |
|---|---|
| match_id | PitchAPI match id |
| period | `FirstHalf` or `SecondHalf` |
| shot_id | PitchAPI shot id (`s_...`); unique within a league. Exact duplicate rows are dropped, and conflicting copies are resolved and logged (see `shot_duplicates_log.csv`) |
| team_id | shooting team |
| player_id, player_name | shooter |
| minute | match minute of the shot |
| x, y | shot location in PitchAPI pitch coordinates (x toward the opponent's goal) |
| xg | expected goals: the probability that a shot like this is scored, from PitchAPI's xG model |
| xgot | expected goals on target: post-shot xG using where the shot was placed; 0 when off target |
| is_on_target | shot on target: goals and saved shots. Shots blocked by a defender are **not** on target; PitchAPI's own `is_on_target` flag counts them, so it is combined with `is_blocked` here |
| is_inside_box | shot taken inside the penalty area |
| shot_type | body part, e.g. `LeftFoot`, `RightFoot`, `Header` |
| situation | phase of play, e.g. `RegularPlay`, `SetPiece`, `Penalty`, `FastBreak` |
| event_type | outcome, e.g. `Goal`, `Miss`, `AttemptSaved`, `Post` |
| is_own_goal | TRUE for own goals, which the feed logs as a `Goal` "shot" by the defending player's team, taken from near their own goal line (x < 50), with xG 0 and no xGOT. Left out of team shot counts |

## team_match_stats.csv: one row per team per played match (2 per match)

### Core columns

| Column | Meaning |
|---|---|
| league, season, match_id, date | as in `matches` |
| team_id, team | this team |
| opponent_id, opponent | the other team |
| is_home | TRUE for the home side |
| goals_for, goals_against | final score from this team's point of view |
| shots, shots_on_target | this team's shot counts (from `shots`, excluding own goals). `shots` includes blocked shots, `shots_on_target` does not |
| xg, xgot | this team's summed shot xG and xGOT |
| shots_against, shots_on_target_against, xg_against, xgot_against | the opponent's totals |
| shots_available | TRUE when the shots response exists, so zeros are real zeros |

### Advanced columns

These come from PitchAPI `/matches/{id}/advanced` and are flattened as `group_metric`. They are **empty for seasons where the API has no advanced data** (in LaLiga, before 2024/25). PitchAPI doesn't document its exact formulas; the meanings below are the standard definitions of these metrics.

| Column(s) | Meaning |
|---|---|
| actions | on-ball actions recorded for the team |
| possession_value_xt_total | expected threat (xT) added by moving the ball into more dangerous zones |
| possession_value_vaep_total, _offensive, _defensive | VAEP: value of actions, i.e. the change in the chance of scoring minus the chance of conceding |
| possession_value_pv_total, _offensive, _defensive | PitchAPI's possession-value model, split the same way |
| passing_passes, passing_pass_accuracy | passes attempted and % completed |
| passing_progressive_passes, passing_progressive_pass_distance | passes that move the ball substantially toward goal, and their total distance (m) |
| passing_passes_into_box, passing_key_passes, passing_assists | passes into the penalty area, passes leading to a shot, and assists |
| passing_through_balls, passing_crosses, passing_switches | pass types |
| carrying_carries, carrying_carry_distance | carries (dribbling the ball forward) and their distance (m) |
| carrying_progressive_carries, carrying_progressive_carry_distance | carries that move the ball substantially toward goal |
| carrying_carries_into_final_third, carrying_carries_into_box | carries ending in the final third or the box |
| carrying_take_ons, carrying_take_ons_won | dribbles past an opponent, attempted and successful |
| carrying_miscontrols, carrying_dispossessed | lost touches and times tackled off the ball |
| creation_sca, creation_gca | shot-creating and goal-creating actions (the two actions before a shot or goal) |
| creation_sca_breakdown_pass_live, _pass_dead, _take_on, _shot, _foul_drawn, _defensive | the SCA split by type of action |
| creation_chances_created, creation_second_assists | chances created; the pass before the assist |
| creation_xag | expected assisted goals: xG of the shots this team's passes set up |
| defending_tackles, _interceptions, _blocks, _clearances | defensive actions by type |
| defending_duels_won, _aerials, _aerials_won, _challenges | duels and aerial contests |
| defending_ppda | passes allowed per defensive action in the opponent's half; lower means more pressing |
| defending_opponent_passes, defending_defensive_actions | the two parts of PPDA |
| defending_avg_defensive_action_x | average pitch position of defensive actions (higher = further up the pitch) |
| defending_high_turnovers | ball wins high up the pitch |
| defending_counterpress_regains_5s | ball regains within 5 seconds of losing it |
| defending_ball_recovery_time | average seconds to win the ball back |
| territory_possession_pct | possession % |
| territory_field_tilt | share of final-third touches between the two teams (%) |
| territory_final_third_entries, territory_box_entries | entries into the final third and the box |
| territory_avg_action_x | average pitch position of the team's actions |
| tempo_passes_per_sequence, tempo_sequence_time | average passes and seconds per possession sequence |
| tempo_direct_speed | speed of ball progression toward goal |
| tempo_buildup_attacks, tempo_direct_attacks | possessions classed as slow build-up or direct attacks |

## odds.csv: one row per PitchAPI match joined to a football-data.co.uk row

Built locally by `R/snapshot.R` from football-data.co.uk files you download yourself, and **not committed**, because that data is for private use (see the README's "Data sources and terms"). The same applies to `output/<league>/backtest_predictions.csv`, which holds each match's closing-line probabilities.

| Column | Meaning |
|---|---|
| league, season, match_id | joined PitchAPI match |
| fd_date | football-data match date (UK) |
| fd_home, fd_away | football-data team names |
| fd_home_goals, fd_away_goals | football-data final score (`FTHG`, `FTAG`), used to cross-check |
| date_diff_days | fd_date minus PitchAPI date |
| date_check_ok | TRUE when the two dates are within 1 day |
| market_source | which closing line was used: `pinnacle_close` (`PSC*`), else `avg_close` (`AvgC*`), else `betfair_exchange_close` (`BFEC*`) |
| market_p_home, market_p_draw, market_p_away | closing no-vig probabilities: each 1/odds divided by the sum of the three |
| market_margin | bookmaker margin of that line: sum of 1/odds minus 1 |
| PSCH, PSCD, PSCA | Pinnacle closing decimal odds (home/draw/away) |
| AvgCH, AvgCD, AvgCA | market-average closing odds |
| BFECH, BFECD, BFECA | Betfair Exchange closing odds |

## odds_join_log.csv: rows that didn't join cleanly

| Column | Meaning |
|---|---|
| issue | `unmapped_team_name`, `odds_row_without_pitchapi_match`, `played_match_without_odds_row`, `date_mismatch_over_1_day`, or `extra_fixture_not_in_league_table` |
| team | the unmapped football-data name (unmapped rows only) |
| season, home, away | the match |
| fd_date, date | football-data and PitchAPI dates, where known |
| match_id | PitchAPI id, where known |
| date_diff_days | for date mismatches |

## shot_duplicates_log.csv: shot ids that appeared with conflicting values

Same columns as `shots.csv`, one row per conflicting copy, plus:

| Column | Meaning |
|---|---|
| team_in_match | the copy's `team_id` is one of that match's two teams |
| kept | TRUE for the copy kept in `shots.csv`. Rule: prefer `team_in_match`, then the earliest match date, then the first in feed order |

The file is empty in all five leagues, because the feed has no duplicate shots. The one apparent case, 27 Ligue 1 shot ids found in two matches, was a cache bug and not a feed problem. Windows file names ignore case, so the match ids `m_0fwxH9` and `m_0FWXh9` shared one cached file. Ids that collide this way now get a case-spelling suffix in their cache file name (`case_safe_stem()` in `R/snapshot.R`), and a data check rejects any shot by a team that isn't playing in that match.

## Other files

- `data/team_name_map.csv` (`league, football_data, pitchapi`): maps football-data team names to PitchAPI names.
- `data/point_deductions.csv`: one row per change to a team's points, dated when it took effect, so appeals appear as separate rows (Everton 2023/24: −10, +4, −2 = −8).
  - Columns: `league, season, team` (PitchAPI name), `points_change` (negative = deduction), `date_applied`, `date_note` (what the date is, e.g. the disciplinary commission's decision date), `reason`, `source_url`.
- `data/league_formats.csv` (`league, season, n_teams, n_relegated_direct, relegation_playoff_position, note, source_url`): the format of each league-season. Ligue 1 had 20 clubs until 2022/23, relegated 4 with no play-off in 2022/23 to cut to 18, and from 2023/24 has 2 down plus a 16th-place play-off. The Bundesliga has 2 down plus a 16th-place play-off. The season sim and sim backtest read their cut-offs from this file, and a season missing from it is an error.
  - In the sim output, `p_relegation` is the direct places only. `p_relegation_playoff` is the chance of finishing in the play-off place (NA where there isn't one). The play-off itself isn't simulated.
  - The sims add the changes in force on the run date to the starting table. The sim backtest uses only changes applied before its 23 December cutoff, plus all changes in the final table. The luck table reports `points_deducted` and `official_points`, but its luck figure stays on-pitch.
- `output/<league>/`: model results (`backtest_*.csv`, `luck_table.csv`, `season_sim/season_sim_<league>_<date>.csv`). The columns are described in the header comment of the script that writes each file.
