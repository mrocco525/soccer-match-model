# Data store schema (`data/soccer.duckdb`)

Built by `R/data_store.R` from the CSVs in `data/processed/<league>/`. Every table has a `league` column (`laliga`, later `premier_league`, ...). Reloading a league replaces only that league's rows. The DDL lives in `schema_sql` in `R/data_store.R`.

## `matches`: one row per fixture (played or not)

| Column | Type | Notes |
|---|---|---|
| league, season | VARCHAR | season as `2021/2022` |
| match_id | VARCHAR | PitchAPI id (`m_...`). Primary key with league |
| date | DATE | PitchAPI date (UTC) |
| time_utc | VARCHAR | kickoff timestamp |
| status | VARCHAR | `finished`, `upcoming`, ... |
| home_team_id, home_team, away_team_id, away_team | VARCHAR | PitchAPI ids and names |
| home_goals, away_goals | INTEGER | NULL until played |
| is_played | BOOLEAN | finished, with both scores |

## `shots`: one row per shot

| Column | Type | Notes |
|---|---|---|
| league, match_id | VARCHAR | |
| period | VARCHAR | `FirstHalf` / `SecondHalf` |
| shot_id | VARCHAR | primary key with league |
| team_id, player_id, player_name | VARCHAR | |
| minute | INTEGER | |
| x, y | DOUBLE | PitchAPI pitch coordinates |
| xg | DOUBLE | expected goals |
| xgot | DOUBLE | expected goals on target (0 when off target) |
| is_on_target, is_inside_box | BOOLEAN | is_on_target excludes blocked shots, unlike the raw PitchAPI flag |
| shot_type, situation, event_type | VARCHAR | foot or header; open play, set piece or penalty; and the outcome |

Own goals are not shots, so a team's goals can exceed what its shots alone explain.

## `team_match_stats`: one row per team per played match

| Column | Type | Notes |
|---|---|---|
| league, season, match_id, date | | |
| team_id, team, opponent_id, opponent | VARCHAR | primary key: league + match_id + team_id |
| is_home | BOOLEAN | |
| goals_for, goals_against | INTEGER | from PitchAPI |
| shots, shots_on_target, xg, xgot | DOUBLE | summed from `shots` |
| shots_against, shots_on_target_against, xg_against, xgot_against | DOUBLE | the opponent's totals |
| shots_available | BOOLEAN | the shots response exists, so 0 really means zero shots |
| *advanced metrics* | DOUBLE | PitchAPI `/matches/{id}/advanced`, flattened with `_`: `actions`, `possession_value_*` (xT, VAEP, PV), `passing_*`, `carrying_*`, `creation_*` (SCA, GCA, xAG), `defending_*` (PPDA, ...), `territory_*` (possession, field tilt), `tempo_*`. NULL where the API had no advanced data (early 2021/22) |

## `odds`: one row per PitchAPI match joined to a football-data.co.uk row

| Column | Type | Notes |
|---|---|---|
| league, season, match_id | VARCHAR | primary key: league + match_id |
| fd_date | DATE | football-data date (UK) |
| fd_home, fd_away | VARCHAR | football-data team names |
| fd_home_goals, fd_away_goals | INTEGER | used to cross-check scores |
| date_diff_days, date_check_ok | DOUBLE, BOOLEAN | dates must agree within 1 day |
| market_source | VARCHAR | `pinnacle_close`, else `avg_close`, else `betfair_exchange_close` |
| market_p_home, market_p_draw, market_p_away | DOUBLE | closing no-vig probabilities (proportional method) |
| market_margin | DOUBLE | overround of the chosen line |
| PSCH..PSCA, AvgCH..AvgCA, BFECH..BFECA | DOUBLE | raw closing decimal odds |

Join rule: season + home team + away team, after mapping names with `data/team_name_map.csv`, then a date check. Rows that don't line up go to `data/processed/<league>/odds_join_log.csv`.

## Checks (run on every load; any failure stops the script)

1. No duplicate match ids in `matches` or `odds`, and no duplicate shot ids.
2. Every played match has exactly two `team_match_stats` rows.
3. Scores agree between PitchAPI and football-data.
4. Every played match has xG (shots response present, xG not NULL), and xG is between 0 and 10.
5. Every played match more than 7 days old has closing market probabilities.
6. Market probabilities sum to 1.
