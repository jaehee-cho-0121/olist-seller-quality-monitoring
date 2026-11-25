"""4단계: 위험 셀러 판정 규칙 백테스트 + SP 공정성 + 블랙프라이데이 진단 (s4_*, s5_bf_diag_*)."""
import altair as alt
import pandas as pd
import streamlit as st

from dashboard.charts import BLUE, GROUP_COLORS, ORANGE
from dashboard.data import fisher_two_sided, load

main = load("s4_backtest_main").iloc[0]
supp = load("s4_backtest_supplementary")
cvt = load("s4_calib_vs_test")
fair = load("s4_fairness_sp").set_index("seller_group")
bf = load("s5_bf_diag_groups")

st.title("Risk-Seller Backtest")

st.info(
    f"""**Rule (fixed before the test):** flag a seller if their earlier-period ship-out **excess late count**
≥ **{main['threshold_excess']:.2f}** (top {main['top_q_pct']}% of sellers in the calibration period).

**Label:** the seller *worsened* if their later-period ship-out excess late count > **{main['label_k']}**.

**Leakage control:** rule, threshold and label were chosen on the calibration pair
(Jan–May 2017 → Jul–Dec 2017). The test pair (Jul–Nov 2017 → Jan–Jun 2018) was evaluated **once**, with the
threshold carried over unchanged. One buffer month separates the earlier and later windows."""
)

# ---- 메인 결과 ----
st.subheader(f"Test result ({main['pair']}, {main['n_evaluated']} sellers)")
c = st.columns(5)
c[0].metric("Precision", f"{main['precision_pct']:.2f}%", help="Flagged sellers that actually worsened")
c[1].metric("Recall", f"{main['recall_pct']:.2f}%", help="Worsened sellers that were flagged")
c[2].metric("Lift", f"{main['lift']:.2f}x", help="Precision ÷ base rate")
c[3].metric("Base rate", f"{main['base_rate_pct']:.2f}%", help=f"{main['n_positive']} of {main['n_evaluated']} worsened")
c[4].metric("Flagged", f"{main['n_flagged']}")
c[4].caption(f"{main['flagged_sp_pct']:.2f}% SP (vs {main['evaluated_sp_pct']:.2f}% of evaluated)")

m1, m2 = st.columns([2, 3])
with m1:
    st.markdown("**Confusion matrix**")
    st.dataframe(pd.DataFrame(
        {"Worsened": [main["n_tp"], main["n_fn"], main["n_positive"]],
         "Did not worsen": [main["n_fp"], main["n_tn"], main["n_evaluated"] - main["n_positive"]],
         "Total": [main["n_flagged"], main["n_evaluated"] - main["n_flagged"], main["n_evaluated"]]},
        index=["Flagged", "Not flagged", "Total"],
    ), width="stretch")
    st.caption("About half of flagged sellers did not worsen: use the rule to prioritize manual review, "
               "not for automatic penalties.")

# ---- 보정 쌍 vs 시험 쌍 ----
with m2:
    st.markdown("**Calibration vs test (selected rule)**")
    row = cvt[cvt["result_role"].str.startswith("main")].iloc[0]
    cmp_ = pd.DataFrame({
        "metric": ["Precision", "Recall", "Base rate"] * 2,
        "pair": ["Calibration (S3a)"] * 3 + ["Test (S3b)"] * 3,
        "pct": [row["calib_precision_pct"], row["calib_recall_pct"], row["calib_base_rate_pct"],
                row["test_precision_pct"], row["test_recall_pct"], row["test_base_rate_pct"]],
    })
    domain = ["Calibration (S3a)", "Test (S3b)"]
    cmp_base = alt.Chart(cmp_).encode(
        x=alt.X("metric:N", title=None, sort=["Precision", "Recall", "Base rate"], axis=alt.Axis(labelAngle=0)),
        xOffset=alt.XOffset("pair:N", sort=domain),
        y=alt.Y("pct:Q", title="%", scale=alt.Scale(domainMax=cmp_["pct"].max() * 1.12)),
    )
    st.altair_chart(alt.layer(
        cmp_base.mark_bar(cornerRadiusEnd=4).encode(
            color=alt.Color("pair:N", scale=alt.Scale(domain=domain, range=[BLUE, ORANGE]),
                            legend=alt.Legend(title=None, orient="top")),
            tooltip=[alt.Tooltip("pair:N", title="Pair"), alt.Tooltip("metric:N", title="Metric"),
                     alt.Tooltip("pct:Q", title="%")]),
        cmp_base.mark_text(baseline="bottom", dy=-3, fontSize=11, color="#333333").encode(
            text=alt.Text("pct:Q", format=".2f")),
    ).properties(height=240), width="stretch")
    st.caption(f"Test performance did not collapse (precision {row['calib_precision_pct']:.2f} → "
               f"{row['test_precision_pct']:.2f}). It is not evidence that the rule is truly better on the test "
               f"period: samples are small ({row['calib_n_evaluated']} and {row['test_n_evaluated']} sellers).")

# ---- 사후 보조 보고: 기준값을 바꾸면 ----
st.subheader("Threshold trade-off (reported after selection)")
st.caption("Not used to choose the rule. Shown to make the precision–recall trade-off visible. Label k fixed.")
tr = pd.concat([pd.DataFrame([main]), supp])
tr = tr[tr["label_k"] == main["label_k"]].sort_values("top_q_pct")
tr_long = tr.melt(id_vars=["top_q_pct", "threshold_excess", "n_flagged", "result_role"],
                  value_vars=["precision_pct", "recall_pct"], var_name="metric", value_name="pct")
tr_long["metric"] = tr_long["metric"].map({"precision_pct": "Precision", "recall_pct": "Recall"})
# x축은 실제로 시험한 q 네 개만 (범주형): q=5 / q=10 / q=20 / q=30
tr_long["q"] = "q=" + tr_long["top_q_pct"].astype(int).astype(str)
q_order = ["q=" + str(int(v)) for v in sorted(tr["top_q_pct"].unique())]
base_tr = alt.Chart(tr_long).encode(
    x=alt.X("q:N", sort=q_order, title="Top q% flagged in calibration (threshold source)",
            axis=alt.Axis(labelAngle=0)),
    y=alt.Y("pct:Q", title="%", scale=alt.Scale(domain=[0, 100])),
    color=alt.Color("metric:N", scale=alt.Scale(domain=["Precision", "Recall"], range=[BLUE, ORANGE]),
                    legend=alt.Legend(title=None, orient="top")),
)
sel = alt.Chart(pd.DataFrame({"q": [f"q={int(main['top_q_pct'])}"]})).mark_rule(
    color="#8c8c8c", strokeDash=[4, 3]).encode(x=alt.X("q:N", sort=q_order))
st.altair_chart(alt.layer(
    sel, base_tr.mark_line(strokeWidth=2),
    base_tr.mark_point(size=80, filled=True).encode(tooltip=[
        alt.Tooltip("top_q_pct:Q", title="q (%)"), alt.Tooltip("threshold_excess:Q", title="Threshold"),
        alt.Tooltip("n_flagged:Q", title="Flagged"), alt.Tooltip("metric:N", title="Metric"),
        alt.Tooltip("pct:Q", title="%"), alt.Tooltip("result_role:N", title="Role")]),
).properties(height=260), width="stretch")
st.caption(f"Dashed line = the pre-selected q = {main['top_q_pct']}%.")

# ---- 공정성: SP vs 비SP ----
st.subheader("Fairness check: SP vs non-SP sellers (diagnosis only, rule unchanged)")
sp, ns = fair.loc["SP"], fair.loc["non-SP"]
p_fpr = fisher_two_sided(int(sp["n_fp"]), int(sp["n_tn"]), int(ns["n_fp"]), int(ns["n_tn"]))
p_rec = fisher_two_sided(int(sp["n_tp"]), int(sp["n_fn"]), int(ns["n_tp"]), int(ns["n_fn"]))
FAIR = {"base_rate_pct": "Worsened (base rate)", "flagged_rate_pct": "Flagged",
        "precision_pct": "Precision", "recall_pct": "Recall", "false_positive_rate_pct": "False positive rate",
        "front_ship_late_pct": "Earlier ship-out late", "back_ship_late_pct": "Later ship-out late"}
fl = fair.loc[["SP", "non-SP"], list(FAIR)].reset_index().melt(id_vars="seller_group", var_name="metric", value_name="pct")
fl["metric"] = fl["metric"].map(FAIR)
st.altair_chart(alt.Chart(fl).mark_bar(cornerRadiusEnd=4).encode(
    x=alt.X("metric:N", sort=list(FAIR.values()), title=None, axis=alt.Axis(labelAngle=0, labelLimit=120)),
    xOffset=alt.XOffset("seller_group:N", sort=["SP", "non-SP"]),
    y=alt.Y("pct:Q", title="%"),
    color=alt.Color("seller_group:N", scale=alt.Scale(domain=["SP", "non-SP"], range=[GROUP_COLORS["SP"], GROUP_COLORS["non-SP"]]),
                    legend=alt.Legend(title=None, orient="top")),
    tooltip=[alt.Tooltip("seller_group:N", title="Group"), alt.Tooltip("metric:N", title="Metric"),
             alt.Tooltip("pct:Q", title="%")],
).properties(height=280), width="stretch")
st.markdown(
    f"""- Among sellers who did **not** worsen, **{sp['false_positive_rate_pct']:.2f}%** of SP sellers were flagged vs
**{ns['false_positive_rate_pct']:.2f}%** of non-SP ({int(sp['n_fp'])}/{int(sp['n_fp'] + sp['n_tn'])} vs
{int(ns['n_fp'])}/{int(ns['n_fp'] + ns['n_tn'])}; Fisher exact two-sided p = {p_fpr:.3f}). Recall difference p = {p_rec:.3f}.
- SP sellers really did ship late more often in the earlier period ({sp['front_ship_late_pct']:.2f}% vs
{ns['front_ship_late_pct']:.2f}%), but the gap closed later ({sp['back_ship_late_pct']:.2f}% vs {ns['back_ship_late_pct']:.2f}%).
- With small groups ({int(ns['n_fp'])} non-SP false positives) this is a warning sign, not a proven bias.
If used in operations, show that SP flags carry a higher false-positive risk."""
)

# ---- 블랙프라이데이 진단 ----
st.subheader("Diagnosis: does Black Friday (Nov 2017) explain the SP false positives?")
st.caption(f"Same {main['n_evaluated']} sellers and labels; earlier window shortened to Jul–Oct 2017 and platform "
           "average recomputed; threshold unchanged. Diagnosis only — the rule is not changed on the test pair.")
g = bf[bf["seller_group"] != "all"].copy()
g["version"] = g["version"].map({"with_nov": "With Nov 2017", "without_nov": "Without Nov 2017"})
vdom = ["With Nov 2017", "Without Nov 2017"]
gl = g.melt(id_vars=["seller_group", "version"], value_vars=["front_ship_late_pct", "n_flagged", "n_fp"],
            var_name="metric", value_name="value")
d1, d2 = st.columns(2)
for col, metric, title in [(d1, "front_ship_late_pct", "Earlier-period ship-out late rate (%)"),
                           (d2, "n_fp", "False positives (sellers)")]:
    with col:
        st.altair_chart(alt.Chart(gl[gl["metric"] == metric]).mark_bar(cornerRadiusEnd=4).encode(
            x=alt.X("seller_group:N", title=None, sort=["SP", "non-SP"], axis=alt.Axis(labelAngle=0)),
            xOffset=alt.XOffset("version:N", sort=vdom),
            y=alt.Y("value:Q", title=title),
            color=alt.Color("version:N", scale=alt.Scale(domain=vdom, range=[BLUE, ORANGE]),
                            legend=alt.Legend(title=None, orient="top")),
            tooltip=[alt.Tooltip("seller_group:N", title="Group"), alt.Tooltip("version:N", title="Version"),
                     alt.Tooltip("value:Q", title=title)],
        ).properties(height=240), width="stretch")
gi = g.set_index(["seller_group", "version"])
fpr_wo = {grp: gi.loc[(grp, "Without Nov 2017"), "n_fp"] / (fair.loc[grp, "n_fp"] + fair.loc[grp, "n_tn"]) * 100
          for grp in ["SP", "non-SP"]}
st.markdown(
    f"""- Removing November shrinks the SP − non-SP gap in earlier ship-out late rate from
{gi.loc[('SP', 'With Nov 2017'), 'front_ship_late_pct'] - gi.loc[('non-SP', 'With Nov 2017'), 'front_ship_late_pct']:.2f} pp to
{gi.loc[('SP', 'Without Nov 2017'), 'front_ship_late_pct'] - gi.loc[('non-SP', 'Without Nov 2017'), 'front_ship_late_pct']:.2f} pp.
- But the false-positive gap remains: {fpr_wo['SP']:.2f}% vs {fpr_wo['non-SP']:.2f}% without November.
Black Friday raised all flags about evenly, so it does **not** explain the SP false positives on its own.
- Next-version idea (to be re-validated on new data): adjust for peak seasons in the scoring window."""
)

with st.expander("Data tables"):
    st.dataframe(cvt, hide_index=True, width="stretch")
    st.dataframe(fair.reset_index(), hide_index=True, width="stretch")
    st.dataframe(load("s5_bf_diag_outcomes"), hide_index=True, width="stretch")
