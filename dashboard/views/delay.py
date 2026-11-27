"""3단계: 지연일수 vs 리뷰, 지연의 지역 구조 (s3_*)."""
import altair as alt
import pandas as pd
import streamlit as st

from dashboard.charts import BLUE, GROUP_COLORS, ORANGE, hbar
from dashboard.data import load

bins = load("s3_delay_bin_metrics")
pct = load("s3_delay_days_percentiles").set_index("pctile")["delay_days"]
cust = load("s3_customer_state_metrics")
routes = load("s3_route_group_metrics")
same = load("s3_same_dest_sp_vs_other")

BIN_LABELS = {
    "early_21plus": "21+ days early", "early_11_20": "11–20 early", "early_6_10": "6–10 early",
    "early_1_5": "1–5 early", "on_time_day": "On the day", "late_1_2": "1–2 late",
    "late_3_5": "3–5 late", "late_6_10": "6–10 late", "late_11plus": "11+ late",
}
MIN_DEST_ORDERS = 100  # sql/04_delay_vs_review.sql [S3-7]: 양쪽 모두 판정 대상 100건 이상인 고객 주만
ROUTE_LABELS = {"1_SP_to_SP": "SP → SP", "2_SP_to_other": "SP → other state",
                "3_nonSP_same_state": "non-SP → same state", "4_nonSP_other_state": "non-SP → other state"}

st.title("Delay vs Reviews")
st.caption("Delay days = delivered date − estimated delivery date (negative = early). "
           "Delivered orders with a known estimated date only.")

late_bins = bins[bins["delay_bin"].str.startswith("late")]
c = st.columns(4)
c[0].metric("Median delay days", f"{pct[50]:+d}", help=f"90th percentile {pct[90]:+d}, 99th {pct[99]:+d}")
c[1].metric("Orders delivered late", f"{late_bins['share_of_orders_pct'].sum():.2f}%",
            help=f"{late_bins['n_orders'].sum():,} of {bins['n_orders'].sum():,} orders")
c[2].metric("Share of 1-star reviews from late orders",
            f"{late_bins['n_one_star'].sum() / bins['n_one_star'].sum() * 100:.2f}%",
            help=f"{late_bins['n_one_star'].sum():,} of {bins['n_one_star'].sum():,} 1-star reviews on delivered orders "
                 "judged for delay (reviews on canceled or undelivered orders are not counted)")
c[3].metric("1-star share, 1–2 days late", f"{bins.set_index('delay_bin').loc['late_1_2', 'one_star_rate_pct']:.2f}%")
c[3].caption(f"vs {bins.set_index('delay_bin').loc['on_time_day', 'one_star_rate_pct']:.2f}% for orders arriving on the day")

# ---- 지연 구간별 리뷰 ----
st.subheader("Review score by delay bin")
METRICS = {"low_score_rate_pct": "1–2 star share (%)", "one_star_rate_pct": "1-star share (%)",
           "avg_review_score": "Average score (1–5)"}
m = st.segmented_control("Metric", list(METRICS), default="low_score_rate_pct",
                         format_func=METRICS.get) or "low_score_rate_pct"
b = bins.copy()
b["bin"] = b["delay_bin"].map(BIN_LABELS)
b["timing"] = b["delay_bin"].map(lambda x: "Late" if x.startswith("late") else "Early or on the day")
bin_x = alt.X("bin:N", sort=list(b["bin"]), title="Delivered vs estimated date", axis=alt.Axis(labelAngle=0))
bin_y = alt.Y(f"{m}:Q", title=METRICS[m], scale=alt.Scale(domainMax=b[m].max() * 1.1))
bin_bars = alt.Chart(b).mark_bar(cornerRadiusEnd=4).encode(
    x=bin_x, y=bin_y,
    color=alt.Color("timing:N", scale=alt.Scale(domain=["Early or on the day", "Late"], range=[BLUE, ORANGE]),
                    legend=alt.Legend(title=None, orient="top")),
    tooltip=[alt.Tooltip("bin:N", title="Bin"), alt.Tooltip("n_orders:Q", title="Orders", format=","),
             alt.Tooltip("share_of_orders_pct:Q", title="Share of orders (%)"),
             alt.Tooltip(f"{m}:Q", title=METRICS[m])],
)
bin_labels = alt.Chart(b).mark_text(baseline="bottom", dy=-3, fontSize=11, color="#333333").encode(
    x=bin_x, y=bin_y, text=alt.Text(f"{m}:Q", format=".2f"))
st.altair_chart((bin_bars + bin_labels).properties(height=300), width="stretch")
st.caption("Scores drop as soon as the estimated date is missed and flatten from about 6 days late. "
           "Arriving earlier helps only a little. This is an association: late orders also differ in region, "
           "category and seller.")

# ---- 고객 주별 지연 ----
st.subheader("Late rate by customer (destination) state")
min_n = st.slider("Minimum eligible orders per state", 0, 1000, 100, step=50,
                  help="States with few orders have unstable rates (e.g. AP, RR).")
platform_rate = cust["n_late"].sum() / cust["n_delay_eligible"].sum() * 100
cs = cust[cust["n_delay_eligible"] >= min_n]
st.caption(f"{len(cs)} of {len(cust)} states shown. Dashed line = platform average {platform_rate:.2f}%.")
st.altair_chart(hbar(cs, "customer_state", "late_rate_pct", "Late rate (%)", tooltip=[
    alt.Tooltip("customer_state:N", title="State"),
    alt.Tooltip("n_delay_eligible:Q", title="Eligible orders", format=","),
    alt.Tooltip("late_rate_pct:Q", title="Late rate (%)"),
    alt.Tooltip("excess_late:Q", title="Excess late (count)"),
    alt.Tooltip("avg_days_late_when_late:Q", title="Avg days late, when late"),
], ref_value=platform_rate, ref_label="Platform average", label_format=".2f"), width="stretch")

# ---- 경로 4조합 ----
st.subheader("Route: seller state → customer state")
r = routes.copy()
r["route"] = r["route_group"].map(ROUTE_LABELS)
r1, r2 = st.columns([3, 2])
with r1:
    st.altair_chart(alt.Chart(r).mark_bar(cornerRadiusEnd=4, color=BLUE).encode(
        y=alt.Y("route:N", sort=list(r["route"]), title=None),
        x=alt.X("late_rate_pct:Q", title="Late rate (%)"),
        tooltip=[alt.Tooltip("route:N", title="Route"), alt.Tooltip("n_sellers:Q", title="Sellers"),
                 alt.Tooltip("n_delay_eligible:Q", title="Eligible orders", format=","),
                 alt.Tooltip("late_rate_pct:Q", title="Late rate (%)"),
                 alt.Tooltip("excess_late_vs_dest:Q", title="Excess vs destination average")],
    ).properties(height=200), width="stretch")
with r2:
    sp_other = r.set_index("route_group").loc["2_SP_to_other"]
    nsp_other = r.set_index("route_group").loc["4_nonSP_other_state"]
    # 값이 길면 좁은 화면에서 잘리므로 SP / 비SP 를 지표 두 개로 나눈다
    st.markdown("**Cross-state late rate**")
    m_sp, m_ns = st.columns(2)
    m_sp.metric("SP sellers", f"{sp_other['late_rate_pct']:.2f}%")
    m_ns.metric("non-SP sellers", f"{nsp_other['late_rate_pct']:.2f}%")
    sp_excess = r[r["route_group"].str.contains("_SP_")]["excess_late_vs_dest"].sum()
    st.caption(f"Excess late vs each customer state's own average, SP sellers combined: {sp_excess:+.2f} orders. "
               "SP sellers are not late just because they ship far.")

# ---- 같은 배송지에서 SP vs 다른 주 셀러 ----
st.subheader("Same destination, SP sellers vs sellers from other states")
SAME = {
    "late": ("late_rate_sp_pct", "late_rate_other_pct", "Late rate (%)"),
    "promised": ("avg_promised_days_sp", "avg_promised_days_other", "Promised days (purchase → estimate)"),
    "actual": ("avg_actual_days_sp", "avg_actual_days_other", "Actual days (purchase → delivery)"),
}
k = st.segmented_control("Compare", list(SAME), default="late",
                         format_func=lambda x: SAME[x][2]) or "late"
sp_col, ot_col, title = SAME[k]
n_sp_higher = int((same[sp_col] > same[ot_col]).sum())
st.caption(f"{len(same)} destination states with ≥ {MIN_DEST_ORDERS} eligible orders on both sides; local sellers excluded. "
           f"SP value is higher in {n_sp_higher} of {len(same)} states.")
d = pd.concat([
    same[["customer_state", sp_col]].rename(columns={sp_col: "value"}).assign(group="SP"),
    same[["customer_state", ot_col]].rename(columns={ot_col: "value"}).assign(group="non-SP"),
])
order = list(same.sort_values(sp_col, ascending=False)["customer_state"])
y = alt.Y("customer_state:N", sort=order, title="Customer state", axis=alt.Axis(labelOverlap=False))
link = alt.Chart(same).mark_rule(color="#8c8c8c", strokeWidth=2).encode(y=y, x=f"{sp_col}:Q", x2=f"{ot_col}:Q")
dots = alt.Chart(d).mark_point(size=90, filled=True, opacity=1).encode(
    y=y, x=alt.X("value:Q", title=title, scale=alt.Scale(zero=False)),
    color=alt.Color("group:N", scale=alt.Scale(domain=["SP", "non-SP"], range=[GROUP_COLORS["SP"], GROUP_COLORS["non-SP"]]),
                    legend=alt.Legend(title=None, orient="top", labelExpr="datum.label == 'SP' ? 'SP sellers' : 'Sellers from other states'")),
    tooltip=[alt.Tooltip("customer_state:N", title="Destination"), alt.Tooltip("group:N", title="Seller group"),
             alt.Tooltip("value:Q", title=title)],
)
st.altair_chart((link + dots).properties(height=28 * len(same)), width="stretch")
st.caption("SP sellers' orders tend to get shorter promised delivery windows and take slightly longer, "
           "so part of the SP gap may come from how the estimated date is set, not only seller quality (hypothesis).")

with st.expander("Data tables"):
    st.dataframe(b.drop(columns=["timing"]), hide_index=True, width="stretch")
    st.dataframe(cust, hide_index=True, width="stretch")
    st.dataframe(same, hide_index=True, width="stretch")
