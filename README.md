# Olist Seller Quality Monitoring (SQL + Streamlit)

SQL analysis of ~99k Brazilian marketplace orders to find where late deliveries, cancellations and low reviews come from, and a backtested rule for flagging sellers for manual review.

Built with AI pair-programming (Claude Code). All analytical decisions — data treatments, metric definitions, backtest design, thresholds — were made and reviewed by me; see the [decision log](#method).

**Dashboard:** https://olist-seller-quality.streamlit.app
(free hosting: if the app has been idle, the first load can take about 30 seconds to wake up)

## Key findings

1. **Reviews drop sharply once an order passes its estimated date.** The share of 1–2 star reviews is 12.43% for orders delivered on the estimated day. It rises to 25.48% at 1–2 days late and 56.73% at 3–5 days late, then flattens near 77–79% after 6+ days. Late orders are 6.8% of the delivered orders judged for delay (96,019) but account for 36.88% of their 1-star reviews. Arriving earlier adds little: the average score is 4.03 on the estimated day vs 4.28–4.33 when 6–20 days early.
2. **Orders from SP sellers arrive late more often — but not because SP sellers ship out later.** Measured at the customer, orders from SP (São Paulo state) sellers that cross a state border are late 9.67% of the time vs 5.84% for non-SP sellers. Measured at the seller (across all sellers, 15 normal months), the ship-out late rate is lower for SP sellers (4.87% vs 5.36%). Orders from SP sellers get shorter promised delivery windows (27.81 vs 29.14 days on average), while actual delivery time differs little (15.97 vs 15.59 days). One hypothesis is that part of the gap comes from how the estimated date is set, not from seller behavior.
3. **The seller-risk rule is useful for prioritizing reviews, with a fairness caveat.** On the test pair (337 sellers, 17.51% base rate) the rule flagged 66 sellers. Precision was 48.48% and recall 54.24%, a 2.77× lift over the base rate, and test results did not fall below calibration (precision 35.90%). Among sellers who did not worsen, 15.14% of SP sellers were flagged vs 6.45% of non-SP sellers (28/185 vs 6/93; Fisher p = 0.051).

Concentration (supporting result): at category and state level, the top 20% of entities hold about the same share of problems as of orders (e.g. late: 77.65% vs 76.20% for categories). At seller level, cancellations are strongly concentrated: 7.57% of sellers produce 80% of cancellations while holding 17.31% of orders.

## Operational recommendations

- **Treat the estimated delivery date as a quality lever.** Most of the review damage happens in the first 1–5 days past the estimate. Accurate promises may matter as much as faster delivery, especially for orders from SP sellers, whose windows are shorter.
- **Use the risk rule as a review queue, not a penalty.** About half of flagged sellers did not worsen.
- **Show a caution note on SP seller flags.** Their false-positive rate was higher in the test pair. Any group-specific threshold would need validation on new data, not on the test pair used here.
- **Decide how to handle peak seasons, and test it on new data.** Black Friday has a large effect on the score. Removing November 2017 from the scoring window moved 28 of the 66 flagged sellers below the threshold and added 8 new ones (66 → 46 flagged). It did not improve precision (45.65% vs 48.48%) and affected SP and non-SP, true and false positives in similar proportions. Whether to adjust for or exclude peak months should be tested on new data.
- **Monitor ship-out late and customer late separately.** In Feb–Mar 2018 the customer late rate reached 14.13% and 18.96% while ship-out late stayed at 8.04% and 5.31%. The delay came mostly after the hand-off to the carrier.

## Questions

1. Are late deliveries, cancellations and low reviews concentrated in particular sellers, categories or states, or do they simply follow order volume?
2. How do review scores change with delivery delay, and does the high late rate of orders from São Paulo (SP) sellers come from shipping routes or from the sellers themselves?
3. Can a simple rule built on an earlier period identify sellers whose ship-out performance gets worse in a later period, and does it flag SP sellers unfairly?
4. What do monthly KPIs look like, and which months are anomalous?

## Method

SQLite + plain SQL (window functions, CTEs, views). Python is used only to load CSVs, run the SQL files and draw the dashboard.

1. **Data quality checks** (`sql/01_data_quality.sql`). Covers key uniqueness, referential integrity, date-order anomalies, multiple reviews per order, multi-seller orders and partial months. Each issue got a written decision, applied in clean views (`sql/02_clean_views.sql`) and checked by row-count reconciliation. For example: the latest review represents the order, "late" compares dates and ignores time of day, and multi-seller orders are excluded from seller metrics (about 1.3% of orders).
2. **Excess counts** (`sql/03_concentration.sql`). Ranking by raw counts favors large sellers, and ranking by rates favors tiny ones. Each entity gets an *excess* count instead: actual problems − denominator × platform-average rate. This is "how many more problems than an average seller of the same size". Excess counts sum to 0 in every dimension (checked).
3. **Delay vs reviews and route structure** (`sql/04_delay_vs_review.sql`). Delay is binned in days against the estimated delivery date. Late rates are compared by seller-state → customer-state route, with an excess measured against each destination state's average.
4. **Calibration and test backtest** (`sql/05_seller_risk.sql`). The score is the seller's *ship-out late* excess: handed to the carrier after the shipping-limit date, which is the part of delivery the seller controls.
   - Calibration pair: score on 2017-01–05, outcome on 2017-07–12. The rule, threshold (top 20% → excess ≥ 1.04) and label (later-period excess > 2) were chosen here.
   - Test pair: score on 2017-07–11, outcome on 2018-01–06. The fixed rule was evaluated once.
   - A one-month buffer separates the scoring and outcome windows. Only sellers with ≥ 10 orders in the scoring window and ≥ 10 ship-out-eligible orders in the outcome window are evaluated.
5. **Fairness check** (post-hoc, rule unchanged). Test-pair results are split by SP vs non-SP sellers, comparing false-positive rates with a Fisher exact test. A follow-up diagnostic checks whether Black Friday 2017 in the scoring window explains the gap.
6. **Monthly KPIs** (`sql/06_monthly_kpis.sql`). Purchase-month cohorts with month-over-month changes (`LAG`) and manually tagged anomalous periods.

**Decision log (Korean): every analytical decision with alternatives and impact counts.**
- [`docs/notes_ko/data_quality_log.md`](docs/notes_ko/data_quality_log.md): data quality issues, the options considered and the chosen treatment
- [`docs/notes_ko/analysis_notes.md`](docs/notes_ko/analysis_notes.md): analysis decisions, backtest design, diagnostics and the full list of limitations

## Data & license

**Code: MIT. Data-derived outputs: CC BY-NC-SA 4.0.**

- Code (`sql/`, `scripts/`, `dashboard/`, `tests/`, `streamlit_app.py`) is licensed under the [MIT License](LICENSE).
- Source: [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) (Kaggle), licensed under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/).
- The raw CSVs and the SQLite database are **not** included in this repository. Download them from Kaggle (see [How to run](#how-to-run)).
- `outputs/` contains only aggregated query results derived from the dataset. They are shared under the same license (CC BY-NC-SA 4.0), for non-commercial use with attribution to Olist.
- Seller IDs are replaced by `Seller #N` labels in all published outputs.
- Analysis period: purchase months 2017-01 to 2018-08 (99,092 orders after cleaning).

## Limitations

- **Correlation, not causation.** Late orders differ from on-time orders in other ways (destination region, product category, seller, order size), so this analysis does not show that delay alone causes low scores.
- **Some reviews come before delivery.** For 5,126 delivered orders the review was requested before the customer received the item, so those reviews may not reflect the final delivery outcome.
- **"Late" is relative to the promise.** It is measured against the platform's estimated delivery date, not absolute delivery time. A seller group can look late because its promised dates are shorter, not only because it ships more slowly.
- **The rule is a prioritization tool.** With precision around 48% (lift 2.8× over the base rate), about half of flagged sellers did not worsen. It is not suitable for automatic penalties.
- **The SP false-positive gap is a warning sign, not a proven bias.** Among the 337 evaluated sellers, SP sellers did ship late more often in the earlier window (5.15% vs 3.98%), but the gap closed in the later window (4.58% vs 4.42%). Removing November 2017 did not remove the gap (10.81% vs 5.38%). The groups are small (6 non-SP false positives).
- **Limited evaluation coverage.** Only sellers with at least 10 orders in the earlier period and at least 10 ship-out-eligible orders in the later period are evaluated (337 sellers in the test pair). New sellers and sellers who stopped selling are not evaluated.

Other limitations are in the [decision log](docs/notes_ko/analysis_notes.md): the remaining overlap after the one-month buffer (27 of 24,201 earlier-window orders), the noisy calibration baseline in Jan–Feb 2017, the purchase-month cohort definition, single-seller scope of the ship-out metric, and route comparisons that control for destination state only.

## Repo structure

```
sql/
  00_schema.sql            table definitions
  01_data_quality.sql      data quality checks (DQ1–DQ16, DI1–DI9)
  02_clean_views.sql       clean views implementing the data decisions
  03_concentration.sql     concentration, Pareto, excess counts, seller labels
  04_delay_vs_review.sql   delay bins vs reviews, route analysis
  05_seller_risk.sql       seller-risk rule: calibration and test backtest, fairness split
  06_monthly_kpis.sql      monthly KPIs, Black Friday diagnostic
scripts/
  load_db.py               data/raw/*.csv -> data/olist.db (SQLite)
  run_sql.py               runs a .sql file, saves "-- @output:" queries to outputs/*.csv
outputs/                   aggregated CSVs (dq/di/cv/qa/dec = checks and decisions; s2–s5 = results)
docs/notes_ko/             decision log (Korean)
dashboard/                 Streamlit pages and chart helpers (reads s2_–s5_ CSVs only)
tests/                     dashboard tests (Streamlit AppTest)
streamlit_app.py           dashboard entry point
```

## How to run

Tested with Python 3.14.8 and Streamlit 1.67.0 (Windows 10).

**Dashboard only** (uses the committed CSVs; no raw data needed):

```bash
python -m venv .venv
# Windows: .venv\Scripts\activate    macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
streamlit run streamlit_app.py
```

**Rebuild everything from raw data:**

1. Download the dataset from Kaggle and put the 9 CSV files in `data/raw/`.
2. Run, from the project root:

```bash
python scripts/load_db.py
python scripts/run_sql.py sql/01_data_quality.sql
python scripts/run_sql.py sql/02_clean_views.sql
python scripts/run_sql.py sql/03_concentration.sql
python scripts/run_sql.py sql/04_delay_vs_review.sql
python scripts/run_sql.py sql/05_seller_risk.sql
python scripts/run_sql.py sql/06_monthly_kpis.sql
```

Reproducibility: a full rebuild from the raw Kaggle CSVs reproduces every committed output (verified with git diff). The full rebuild takes about 15 minutes, mostly sql/05 and sql/06.

**Tests** (dashboard, no server needed): `python tests/test_dashboard.py` and `python tests/test_review_fixes.py` (exit code 1 on any failure).
