"""7단계 대시보드 자동 테스트 (AppTest, 서버 없이 실행).

실행:  python tests/test_dashboard.py   (어느 폴더에서 실행해도 됨. 실패가 있으면 종료 코드 1)
"""
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent   # 프로젝트 루트 = tests/ 의 상위 폴더
sys.path.insert(0, str(ROOT))                   # 페이지가 'from dashboard... import' 를 쓰므로
from streamlit.testing.v1 import AppTest  # noqa: E402

V = str(ROOT / "dashboard" / "views") + os.sep
fails = []


def run(page, setup=None, label=""):
    at = AppTest.from_file(V + page, default_timeout=60)
    at.run()
    if setup:
        setup(at)
    if at.exception:
        fails.append(f"{page} {label}: {[e.message for e in at.exception]}")
    return at


def specs(at):
    out = []
    for el in at.get("vega_lite_chart"):
        sp = json.loads(el.proto.spec)
        import pyarrow as pa
        sp["datasets"] = {d.name: pa.ipc.open_stream(d.data.data).read_all().to_pylist() for d in el.proto.datasets}
        out.append(sp)
    return out


def text_all(at):
    parts = [m.value for m in at.markdown] + [c.value for c in at.caption]
    parts += [f"{m.label}={m.value}" for m in at.metric]
    return "\n".join(parts)


n = 0
# Overview
at = run("overview.py"); n += 1
ov = text_all(at)
# Monthly: 구간 4개
for opt in ["normal", "early_2017", "black_friday_2017", "delivery_disruption_2018"]:
    at = run("monthly.py", lambda a, o=opt: a.button_group[0].set_value(o).run(), opt); n += 1
monthly_specs = specs(at)
# Concentration: 차원 3 × 문제 3 + 슬라이더
for d in ["seller", "seller_state", "category"]:
    for p in ["late", "low_score", "canceled"]:
        def s(a, d=d, p=p):
            a.button_group[0].set_value(d).run(); a.button_group[1].set_value(p).run()
        at = run("concentration.py", s, f"{d}/{p}"); n += 1
at = run("concentration.py", lambda a: a.slider[0].set_value(30).run(), "top30"); n += 1
conc_specs = specs(at)
# Delay: 지표 3 × 비교 3, 슬라이더 0/1000
for m in ["low_score_rate_pct", "one_star_rate_pct", "avg_review_score"]:
    at = run("delay.py", lambda a, m=m: a.button_group[0].set_value(m).run(), m); n += 1
for k in ["promised", "actual"]:
    at = run("delay.py", lambda a, k=k: a.button_group[1].set_value(k).run(), k); n += 1
for v in [0, 1000]:
    at = run("delay.py", lambda a, v=v: a.slider[0].set_value(v).run(), f"min{v}"); n += 1
at = run("delay.py"); delay_specs = specs(at)
# Backtest
at = run("backtest.py"); n += 1
bt_specs = specs(at)

print(f"runs: {n}, exceptions: {len(fails)}")
for f in fails:
    print("FAIL", f)


def check(name, cond):
    print(("OK  " if cond else "FAIL") + " " + name)
    if not cond:
        fails.append(name)


# ---- 1. Overview 발견 2 숫자 (analysis_notes.md 3단계 발견 3 / 5단계 이상 구간 표) ----
check("finding 2 title", "Orders from SP sellers arrive late more often — but not because SP sellers ship out later" in ov)
for s in ["SP sellers=9.67%", "non-SP sellers=5.84%", "4.87% vs 5.36%", "27.81 vs 29.14 days", "15 normal months", "hypothesis"]:
    check(f"overview contains '{s}'", s in ov)
# 다른 발견도 그대로인지
for s in ["12.43%", "25.48%", "56.73%", "6.80%", "36.88%", "48.48%", "2.77x", "15.14%", "6.45%", "54.24%", "17.51%"]:
    check(f"overview contains '{s}'", s in ov)


def layers(spec):
    return spec.get("layer", [spec])


def walk(spec):
    yield spec
    for l in spec.get("layer", []):
        yield from walk(l)


# ---- 2. Monthly: 세로선 레이어가 차트당 1개, tooltip 에 두 계열 ----
for i, sp in enumerate(monthly_specs):
    rules = [l for l in walk(sp) if isinstance(l.get("mark"), dict) and l["mark"].get("type") == "rule"
             and "tooltip" in l.get("encoding", {})]
    check(f"monthly chart {i}: exactly one hover rule layer", len(rules) == 1)
two = [sp for sp in monthly_specs[:2]]
for i, sp in enumerate(two):
    rule = [l for l in walk(sp) if isinstance(l.get("mark"), dict) and l["mark"].get("type") == "rule"
            and "tooltip" in l.get("encoding", {})][0]
    titles = [t.get("title") for t in rule["encoding"]["tooltip"]]
    print("   tooltip:", titles)
    check(f"monthly chart {i}: tooltip shows both series", len([t for t in titles if t and t != "Month"]) >= 2)
    ds = sp["datasets"][rule["data"]["name"]]
    check(f"monthly chart {i}: one rule row per month (20)", len(ds) == 20)

# ---- 3. Concentration ----
par = conc_specs[0]
xs = [l["encoding"]["x"] for l in walk(par) if "encoding" in l and "x" in l["encoding"]]
check("pareto x ticks 0..100 step 10", any(x.get("axis", {}).get("values") == list(range(0, 101, 10)) for x in xs))
check("excess bars have text labels",
      any(isinstance(l.get("mark"), dict) and l["mark"].get("type") == "text" for l in walk(conc_specs[1])))

# ---- 4. Delay ----
check("delay bin bars have text labels",
      any(isinstance(l.get("mark"), dict) and l["mark"].get("type") == "text" for l in walk(delay_specs[0])))
check("customer state bars have text labels",
      any(isinstance(l.get("mark"), dict) and l["mark"].get("type") == "text" for l in walk(delay_specs[1])))

# ---- 5. Backtest ----
cvt_spec, tr_spec = bt_specs[0], bt_specs[1]
check("calib vs test has text labels",
      any(isinstance(l.get("mark"), dict) and l["mark"].get("type") == "text" for l in walk(cvt_spec)))
tr_x = [l["encoding"]["x"] for l in walk(tr_spec) if "encoding" in l and "x" in l["encoding"]]
check("trade-off x nominal q=5/10/20/30",
      all(x.get("type") == "nominal" for x in tr_x) and any(x.get("sort") == ["q=5", "q=10", "q=20", "q=30"] for x in tr_x))
ds_vals = set()
for l in walk(tr_spec):
    if "data" in l and "name" in l["data"]:
        for r in tr_spec["datasets"][l["data"]["name"]]:
            if "q" in r:
                ds_vals.add(r["q"])
check(f"trade-off categories {sorted(ds_vals)}", ds_vals == {"q=5", "q=10", "q=20", "q=30"})

print("\nTOTAL FAILS:", len(fails))
sys.exit(1 if fails else 0)
