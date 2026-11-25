"""5단계: 월별 KPI (s5_monthly_kpis, s5_monthly_ship_late_by_sp, s5_period_summary)."""
import altair as alt
import streamlit as st

from dashboard.charts import GROUP_COLORS, monthly_lines
from dashboard.data import PERIOD_LABELS, load

kpi = load("s5_monthly_kpis")
by_sp = load("s5_monthly_ship_late_by_sp")
periods = load("s5_period_summary")

st.title("Monthly KPIs")
st.caption("Month = purchase month (final outcome of orders placed that month). "
           "Grey bands mark anomalous periods; their summary values are pooled counts, not monthly averages.")

# ---- 구간 요약 타일: 선택한 구간 값 + normal 대비 차이 ----
p = periods.set_index("period_tag")
options = ["normal", "early_2017", "black_friday_2017", "delivery_disruption_2018"]
choice = st.segmented_control(
    "Period", options, default="normal",
    format_func=lambda t: PERIOD_LABELS[t] if t == "normal" else f"{PERIOD_LABELS[t]} ({p.loc[t, 'n_months']} mo)",
) or "normal"
row, base = p.loc[choice], p.loc["normal"]
st.caption(f"Normal months = the {base['n_months']} months outside the three marked periods.")


def delta(col, fmt="{:+.2f} pp"):
    return None if choice == "normal" else fmt.format(row[col] - base[col])


cols = st.columns(6)
cols[0].metric("Orders", f"{row['n_orders']:,}", help=f"{row['n_months']} month(s)")
cols[1].metric("Customer late", f"{row['late_pct']:.2f}%", delta("late_pct"), delta_color="inverse")
cols[2].metric("Seller ship-out late", f"{row['ship_late_pct']:.2f}%", delta("ship_late_pct"),
               delta_color="inverse")
cols[3].metric("Canceled", f"{row['canceled_pct']:.2f}%", delta("canceled_pct"), delta_color="inverse")
cols[4].metric("Avg review score", f"{row['avg_score']:.2f}", delta("avg_score", "{:+.2f}"))
cols[5].metric("1–2 star reviews", f"{row['low_score_pct']:.2f}%", delta("low_score_pct"),
               delta_color="inverse")
if choice != "normal":
    st.caption(f"Deltas are versus the {base['n_months']} normal months.")

# ---- 지연률 두 종류: 같은 단위(%)라 한 축에 같이 그림 ----
st.subheader("Customer late vs seller ship-out late")
st.caption("When the two lines split (Feb–Mar 2018), the delay happened after the seller handed the order to the carrier.")
late_long = kpi.melt(
    id_vars=["purchase_month", "month", "period_tag"],
    value_vars=["late_pct", "ship_late_pct"], var_name="series", value_name="pct",
)
late_long["series"] = late_long["series"].map(
    {"late_pct": "Customer late", "ship_late_pct": "Seller ship-out late"}
)
st.caption("Customer late = delivered after the estimated date. "
           "Seller ship-out late = handed to the carrier after the shipping limit date.")
st.altair_chart(monthly_lines(late_long, "pct", "series", "Late rate (%)", periods), width="stretch")

# ---- SP vs 비SP 출고 지연 ----
st.subheader("Seller ship-out late rate: SP vs non-SP sellers")
sp = by_sp[by_sp["seller_group"] != "all"]
n_sp_higher = int((by_sp.loc[by_sp["seller_group"] == "SP", "sp_gap_pp"] > 0).sum())
st.caption(f"SP sellers shipped late more often than non-SP sellers in {n_sp_higher} of {len(kpi)} months. "
           f"Over the normal months SP was {base['sp_ship_late_pct']:.2f}% vs non-SP {base['nonsp_ship_late_pct']:.2f}%.")
st.altair_chart(
    monthly_lines(sp, "ship_late_pct", "seller_group", "Ship-out late rate (%)", periods,
                  extra_tooltip=[alt.Tooltip("n_ship_eligible:Q", title="Eligible orders", format=","),
                                 alt.Tooltip("n_ship_late:Q", title="Late orders", format=",")],
                  domain=["SP", "non-SP"], colors=GROUP_COLORS),
    width="stretch",
)

# ---- 리뷰·취소: 단위가 비슷해도 의미가 달라 차트를 나눔 ----
c1, c2 = st.columns(2)
with c1:
    st.subheader("1–2 star review share")
    st.altair_chart(monthly_lines(kpi, "low_score_pct", None, "1–2 star share (%)", periods, height=240),
                    width="stretch")
with c2:
    st.subheader("Cancellation rate")
    st.altair_chart(monthly_lines(kpi, "canceled_pct", None, "Canceled (%)", periods, height=240),
                    width="stretch")

# ---- 규모: 주문 수와 활성 셀러 수는 크기가 달라 차트를 나눔 (이중 축 금지) ----
c3, c4 = st.columns(2)
with c3:
    st.subheader("Orders")
    st.altair_chart(monthly_lines(kpi, "n_orders", None, "Orders", periods, height=240, value_format=",",
                                  extra_tooltip=[alt.Tooltip("n_orders_chg_pct:Q", title="MoM change (%)",
                                                             format="+.2f")]),
                    width="stretch")
with c4:
    st.subheader("Active sellers")
    st.altair_chart(monthly_lines(kpi, "n_active_sellers", None, "Sellers with orders", periods, height=240,
                                  value_format=",",
                                  extra_tooltip=[alt.Tooltip("n_active_sellers_chg:Q", title="MoM change",
                                                             format="+,")]),
                    width="stretch")

with st.expander("Data table: monthly KPIs"):
    show = kpi.drop(columns=["month"]).copy()
    show["period_tag"] = show["period_tag"].map(PERIOD_LABELS)
    st.dataframe(show, hide_index=True, width="stretch")
