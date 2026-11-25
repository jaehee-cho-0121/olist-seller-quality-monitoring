"""2단계: 문제 집중도·파레토·초과 건수 순위 (s2_*)."""
import altair as alt
import streamlit as st

from dashboard.charts import color_scale, hbar
from dashboard.data import load

MIN_SELLER_ORDERS = 20  # 2단계 결정 1: 셀러 비율·순위는 주문 20건 이상 셀러만

summary = load("s2_concentration_summary").set_index(["dimension", "problem_type"])
pareto = load("s2_pareto_curve")
bands = load("s2_seller_size_bands")
tables = {
    "seller": load("s2_seller_metrics"),
    "seller_state": load("s2_state_metrics"),
    "category": load("s2_category_metrics"),
}

# 문제 종류별 컬럼 이름 (건수, 분모, 비율, 초과 건수, 규모 구간 합산 비율)
PROBLEMS = {
    "late": dict(label="Late delivery", n="n_late", base="n_delay_eligible", rate="late_rate_pct",
                 excess="excess_late", band="pooled_late_rate_pct",
                 base_label="delivered orders judged for delay"),
    "low_score": dict(label="Low score (1–2)", n="n_low_score", base="n_reviewed",
                      rate="low_score_rate_pct", excess="excess_low_score", band="pooled_low_score_rate_pct",
                      base_label="reviewed orders"),
    "canceled": dict(label="Canceled", n="n_canceled", base="n_orders", rate="cancel_rate_pct",
                     excess="excess_canceled", band="pooled_cancel_rate_pct",
                     base_label="all orders"),
}
DIMENSIONS = {"seller": "Seller", "seller_state": "Seller state", "category": "Product category"}

st.title("Concentration")
st.caption("Is a problem concentrated in a few sellers, states or categories — "
           "or does it simply follow where the orders are?")

f1, f2 = st.columns(2)
dim = f1.segmented_control("Dimension", list(DIMENSIONS), default="seller",
                           format_func=DIMENSIONS.get) or "seller"
prob = f2.segmented_control("Problem", list(PROBLEMS), default="late",
                            format_func=lambda k: PROBLEMS[k]["label"]) or "late"
P = PROBLEMS[prob]
s = summary.loc[(dim, prob)]

c = st.columns(4)
# 셀러 지연·저평점은 분모가 1건 이상인 셀러만 센다 (03_concentration.sql [V2-4])
scope = {("seller", "late"): " with at least one delivered order judged for delay",
         ("seller", "low_score"): " with at least one review"}.get((dim, prob), "")
c[0].metric(f"{DIMENSIONS[dim]}s with zero problems", f"{s['pct_entities_zero_problem']:.2f}%",
            help=f"{int(s['n_entities']):,} {DIMENSIONS[dim].lower()}s in total{scope}")
c[1].metric("Top 20%: share of problems", f"{s['top20_problem_share_pct']:.2f}%")
c[2].metric("Top 20%: share of orders", f"{s['top20_base_share_pct']:.2f}%",
            help=f"Share of the denominator ({P['base_label']}) held by the same top-20% group")
c[3].metric("Needed for 80% of problems", f"{s['entities_for_80pct_problem_pct']:.2f}%")
c[3].caption(f"holding {s['base_share_at_80pct_problem_pct']:.2f}% of orders")

gap = s["top20_problem_share_pct"] - s["top20_base_share_pct"]
st.caption(f"Gap between problem share and order share for the top 20%: {gap:+.2f} pp. "
           "A small gap means the problem mostly follows order volume.")

# ---- 파레토 곡선: 같은 x(누적 대상 %)에 문제 누적과 주문 누적 두 선 ----
st.subheader("Pareto curve")
cur = pareto[(pareto["dimension"] == dim) & (pareto["problem_type"] == prob)]
long = cur.melt(id_vars=["entity_rank", "entity", "cum_entity_pct", "n_problem", "n_base"],
                value_vars=["cum_problem_pct", "cum_base_pct"], var_name="series", value_name="cum_pct")
long["series"] = long["series"].map({"cum_problem_pct": "Problems",
                                     "cum_base_pct": "Orders (denominator)"})
domain = ["Problems", "Orders (denominator)"]
hover = alt.selection_point(fields=["entity_rank"], nearest=True, on="pointerover", empty=False)
base = alt.Chart(long).encode(
    x=alt.X("cum_entity_pct:Q", title=f"Cumulative share of {DIMENSIONS[dim].lower()}s (ranked by problems, %)",
            scale=alt.Scale(domain=[0, 100]), axis=alt.Axis(values=list(range(0, 101, 10)))),
    y=alt.Y("cum_pct:Q", title="Cumulative share (%)", scale=alt.Scale(domain=[0, 100])),
    color=alt.Color("series:N", scale=color_scale(domain), legend=alt.Legend(title=None, orient="top")),
)
pareto_chart = alt.layer(
    base.mark_line(strokeWidth=2),
    base.mark_point(size=64, filled=True).encode(opacity=alt.condition(hover, alt.value(1), alt.value(0))),
    base.mark_point(size=300, opacity=0).encode(tooltip=[
        alt.Tooltip("entity_rank:Q", title="Rank"),
        alt.Tooltip("cum_entity_pct:Q", title=f"Top % of {DIMENSIONS[dim].lower()}s"),
        alt.Tooltip("series:N", title="Series"),
        alt.Tooltip("cum_pct:Q", title="Cumulative %"),
    ]).add_params(hover),
).properties(height=320)
st.altair_chart(pareto_chart, width="stretch")

# ---- 초과 건수 순위 ----
st.subheader("Worse than expected: excess problem count")
st.caption("Excess = actual problems − denominator × platform average rate. "
           "Counts favour big entities and rates favour tiny ones; the excess count reduces both biases.")
t = tables[dim].copy()
label_col = {"seller": "seller_label", "seller_state": "seller_state", "category": "category"}[dim]
if dim == "seller":
    t = t[t["n_orders"] >= MIN_SELLER_ORDERS].copy()  # 필터 결과에 열을 추가하므로 복사본으로
    # CSV에는 seller_id 대신 공개용 번호(Seller #N, 주문 수 순번)만 있다 (03_concentration.sql [V2-1b])
    t["label"] = t["seller_label"] + " (" + t["seller_state"] + ")"
    st.caption(f"Sellers with at least {MIN_SELLER_ORDERS} orders only ({len(t):,} sellers). "
               "Seller #N = rank by order count (#1 has the most orders); real IDs are not published.")
else:
    t["label"] = t[label_col]
top_n = st.slider("Show top", 5, 30, 15, step=5)
top = t.dropna(subset=[P["excess"]]).nlargest(top_n, P["excess"])
st.altair_chart(
    hbar(top, "label", P["excess"], "Excess problems (count)", tooltip=[
        alt.Tooltip("label:N", title=DIMENSIONS[dim]),
        alt.Tooltip(f"{P['excess']}:Q", title="Excess count"),
        alt.Tooltip(f"{P['n']}:Q", title="Problems"),
        alt.Tooltip(f"{P['base']}:Q", title="Denominator", format=","),
        alt.Tooltip(f"{P['rate']}:Q", title="Rate (%)"),
    ], label_format=".2f"),
    width="stretch",
)

# ---- 셀러 규모 구간 ----
st.subheader("Seller size bands")
st.caption("Pooled rate within each band. The share of sellers with a late rate ≥ 20% falls sharply "
           "from the 20-order band upward — the reason rate rankings need a minimum order count.")
b1, b2 = st.columns(2)
bars = bands.copy()
bars["band"] = bars["size_band"].str.split(": ").str[1] + " orders"
order = list(bars["band"])
with b1:
    st.altair_chart(alt.Chart(bars).mark_bar(cornerRadiusEnd=4, color="#2a78d6").encode(
        x=alt.X("band:N", sort=order, title="Seller size (orders)", axis=alt.Axis(labelAngle=0)),
        y=alt.Y(f"{P['band']}:Q", title=f"{P['label']} rate (%)"),
        tooltip=[alt.Tooltip("band:N", title="Band"), alt.Tooltip("n_sellers:Q", title="Sellers", format=","),
                 alt.Tooltip("order_share_pct:Q", title="Order share (%)"),
                 alt.Tooltip(f"{P['band']}:Q", title="Pooled rate (%)")],
    ).properties(height=260, title=f"Pooled {P['label'].lower()} rate"), width="stretch")
with b2:
    st.altair_chart(alt.Chart(bars).mark_bar(cornerRadiusEnd=4, color="#2a78d6").encode(
        x=alt.X("band:N", sort=order, title="Seller size (orders)", axis=alt.Axis(labelAngle=0)),
        y=alt.Y("pct_sellers_late_rate_ge_20:Q", title="Sellers with late rate ≥ 20% (%)"),
        tooltip=[alt.Tooltip("band:N", title="Band"), alt.Tooltip("n_sellers:Q", title="Sellers", format=","),
                 alt.Tooltip("pct_sellers_late_rate_ge_20:Q", title="Late rate ≥ 20% (%)")],
    ).properties(height=260, title="Sellers with a late rate of 20% or more"), width="stretch")

with st.expander("Data table: ranking"):
    # 취소는 분모가 n_orders 자체라 중복 컬럼을 없앤다 (dict.fromkeys = 순서 유지 중복 제거)
    cols = list(dict.fromkeys(["label", "n_orders", P["base"], P["n"], P["rate"], P["excess"]]))
    st.dataframe(t[cols].sort_values(P["excess"], ascending=False), hide_index=True, width="stretch")
