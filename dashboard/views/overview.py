"""첫 페이지: 프로젝트 한 줄 설명 + 핵심 발견 3개 (docs/notes_ko/analysis_notes.md 기준, 숫자는 CSV에서 계산) + 페이지 안내·정의·한계."""
import streamlit as st

from dashboard.data import load

kpi = load("s5_monthly_kpis")
bins = load("s3_delay_bin_metrics").set_index("delay_bin")
routes = load("s3_route_group_metrics").set_index("route_group")
sp_vs = load("s3_sp_vs_other_summary").set_index("seller_group")
main = load("s4_backtest_main").iloc[0]
fair = load("s4_fairness_sp").set_index("seller_group")
normal = load("s5_period_summary").set_index("period_tag").loc["normal"]

st.title("Olist Seller Quality Risk Monitoring")
# 프로젝트 한 줄 설명 (7단계 결정 2)
st.markdown(
    "**SQL analysis of a Brazilian marketplace that finds where delivery and review problems come from "
    "and backtests a rule, set only on earlier data, that flags sellers likely to ship late next period.**"
)
st.caption(
    f"Olist public dataset · purchase months {kpi['purchase_month'].min()} to "
    f"{kpi['purchase_month'].max()} · {kpi['n_orders'].sum():,} orders · "
    "every figure on this site is computed from aggregated SQL outputs"
)

st.subheader("Key findings")

# 발견 1 (3단계): 예상일을 넘기면 저평점이 급증
late = bins[bins.index.str.startswith("late")]
late_share = late["n_orders"].sum() / bins["n_orders"].sum() * 100
one_star_share = late["n_one_star"].sum() / bins["n_one_star"].sum() * 100
# 발견 2 (3·5단계): 고객 기준 지연은 SP 셀러 주문이 높지만, 평소 달 출고 지연은 SP가 오히려 낮음
# → 셀러 탓으로 읽히지 않게 제목을 씀. 약속 기간 차이는 가설
sp_o, ns_o = routes.loc["2_SP_to_other"], routes.loc["4_nonSP_other_state"]
# 발견 3 (4단계): 앞 기간만으로 정한 규칙의 시험 성능 + SP 오탐
sp_f, ns_f = fair.loc["SP"], fair.loc["non-SP"]

c1, c2, c3 = st.columns(3)
with c1:
    st.markdown("**1. Missing the estimated date sharply lowers review scores**")
    st.metric("1–2 star share, 3–5 days late", f"{bins.loc['late_3_5', 'low_score_rate_pct']:.2f}%")
    st.caption(
        f"{bins.loc['on_time_day', 'low_score_rate_pct']:.2f}% on the estimated day → "
        f"{bins.loc['late_1_2', 'low_score_rate_pct']:.2f}% at 1–2 days late → "
        f"{bins.loc['late_3_5', 'low_score_rate_pct']:.2f}% at 3–5 days. Late orders are {late_share:.2f}% of "
        f"delivered orders but {one_star_share:.2f}% of their 1-star reviews. Correlation, not proven causation."
    )
with c2:
    st.markdown("**2. Orders from SP sellers arrive late more often — but not because SP sellers ship out later**")
    # 값이 길면 좁은 화면에서 잘리므로 SP / 비SP 를 지표 두 개로 나눈다
    st.caption("Customer late rate, cross-state orders")
    m_sp, m_ns = st.columns(2)
    m_sp.metric("SP sellers", f"{sp_o['late_rate_pct']:.2f}%")
    m_ns.metric("non-SP sellers", f"{ns_o['late_rate_pct']:.2f}%")
    st.caption(
        f"Measured at the customer (delivered after the estimated date), cross-state orders only. "
        f"Seller ship-out late rate over the {normal['n_months']} normal months is actually lower for SP sellers "
        f"({normal['sp_ship_late_pct']:.2f}% vs {normal['nonsp_ship_late_pct']:.2f}% non-SP). "
        f"SP sellers' orders get shorter promised windows "
        f"({sp_vs.loc['SP', 'avg_promised_days']:.2f} vs {sp_vs.loc['other', 'avg_promised_days']:.2f} days), "
        "so part of the gap may come from how the estimated date is set (hypothesis)."
    )
with c3:
    st.markdown(f"**3. A rule fixed on past data flags worsening sellers at {main['lift']:.2f}x the base rate**")
    st.metric("Precision on the test period", f"{main['precision_pct']:.2f}%")
    st.caption(
        f"Recall {main['recall_pct']:.2f}%, base rate {main['base_rate_pct']:.2f}% ({main['n_evaluated']} sellers). "
        f"Threshold chosen on an earlier calibration period and evaluated once. Caution: among sellers that did "
        f"not worsen, {sp_f['false_positive_rate_pct']:.2f}% of SP vs {ns_f['false_positive_rate_pct']:.2f}% of "
        "non-SP sellers were flagged."
    )

st.divider()
st.subheader("Pages")
st.markdown(
    """
- **Monthly KPIs** — orders, late rates, cancellations, review scores and active sellers by purchase month, with anomalous periods marked.
- **Concentration** — are problems concentrated in a few sellers, states or categories, or do they just follow order volume?
- **Delay vs Reviews** — how review scores change with days early/late, and where late deliveries come from.
- **Risk-Seller Backtest** — a ship-out-delay rule chosen on a calibration period and evaluated once on a test period, including an SP vs non-SP fairness check.
"""
)

with st.expander("Definitions"):
    # 전체 셀러 중 SP 비율 59.7% = sellers 테이블(3,095명) 기준. 집계 CSV에는 없는 값이라 문구로 둔다.
    st.markdown(
        f"""
- **Customer late**: delivered to the customer after the platform's estimated delivery date (date comparison).
- **Seller ship-out late**: the seller handed the order to the carrier after the item's shipping limit date (date comparison, single-seller orders only).
- **Low score**: review score of 1 or 2.
- **Excess count**: actual problems − expected problems at the platform average rate. It shows "how many more problems than an average seller of this size".
- **SP**: sellers located in São Paulo state: 59.7% of all sellers, and {main['evaluated_sp_pct']:.2f}% of the {main['n_evaluated']} sellers evaluated in the backtest.
- **pp**: percentage points.
"""
    )

with st.expander("Limitations"):
    st.markdown(
        f"""
- The association between delivery delay and low review scores is correlational. Late orders differ from on-time orders in other ways (destination, category, seller, order size).
- "Late" is measured against the platform's estimated delivery date, not absolute delivery time. A seller group can look late because its promised dates are shorter.
- Months are purchase-month cohorts: a November 2017 order delivered late in December counts toward November.
- With precision around {main['precision_pct']:.0f}%, the rule is suited to prioritizing sellers for manual review, not to automatic penalties.
- Backtest evaluation covers only sellers with at least 10 orders in the earlier period and at least 10 ship-out-eligible orders in the later period ({main['n_evaluated']} sellers in the test pair).
"""
    )

st.divider()
st.caption(
    "Built by Jaehee Cho · "
    "[GitHub](https://github.com/jaehee-cho-0121/olist-seller-quality-monitoring) · "
    "[LinkedIn](https://www.linkedin.com/in/jaehee-cho-j0y)"
)
