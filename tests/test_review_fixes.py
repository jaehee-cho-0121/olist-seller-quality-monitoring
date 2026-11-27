"""코드 리뷰 반영(2026-11-25) 문구·숫자 확인 (AppTest, 서버 없이 실행).

실행:  python tests/test_review_fixes.py   (어느 폴더에서 실행해도 됨. 실패가 있으면 종료 코드 1)
"""
import os
import sys
import warnings
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent   # 프로젝트 루트 = tests/ 의 상위 폴더
sys.path.insert(0, str(ROOT))                   # 페이지가 'from dashboard... import' 를 쓰므로
from streamlit.testing.v1 import AppTest  # noqa: E402

V = str(ROOT / "dashboard" / "views") + os.sep
fails = []


def check(name, cond):
    print(("OK  " if cond else "FAIL") + " " + name)
    if not cond:
        fails.append(name)


def txt(at):
    """화면의 markdown·caption 과 metric '라벨=값|도움말' 을 한 문자열로 (각 metric 뒤에 줄바꿈)."""
    parts = [m.value for m in at.markdown] + [c.value for c in at.caption]
    parts += [f"{m.label}={m.value}|{m.help}" for m in at.metric]
    parts.append("")
    return "\n".join(parts)


ov = txt(AppTest.from_file(V + "overview.py", default_timeout=60).run())
check("overview: 'of their 1-star reviews'", "36.88% of their 1-star reviews" in ov)
check("overview: no 'all 1-star'", "all 1-star" not in ov)
check("overview: SP 59.7% / 67.36% of 337", "59.7% of all sellers, and 67.36% of the 337 sellers" in ov)
check("overview: 10-order wording", "at least 10 ship-out-eligible orders in the later period" in ov)

dl = txt(AppTest.from_file(V + "delay.py", default_timeout=60).run())
check("delay: metric label + 36.88%", "Share of 1-star reviews from late orders=36.88%" in dl)
check("delay: help 3,428 of 9,294", "3,428 of 9,294 1-star reviews on delivered orders" in dl)
check("delay: >= 100 caption", "≥ 100 eligible orders on both sides" in dl)

for prob, base, zero, n in [("late", "delivered orders judged for delay", "56.48%", "|2,923 sellers in total with at least one"),
                            ("low_score", "reviewed orders", "40.32%", "|3,048 sellers in total with at least one review\n"),
                            ("canceled", "all orders", "89.52%", "|3,053 sellers in total\n")]:
    at = AppTest.from_file(V + "concentration.py", default_timeout=60)
    with warnings.catch_warnings(record=True) as w:
        warnings.simplefilter("always")
        at.run(); at.button_group[1].set_value(prob).run()
        sw = [x for x in w if "SettingWithCopy" in str(x.category)]
    t = txt(at)
    check(f"concentration {prob}: zero% {zero}", f"Sellers with zero problems={zero}" in t)
    check(f"concentration {prob}: help '{n}'", n in t)
    check(f"concentration {prob}: denominator '{base}'", f"denominator ({base})" in t)
    check(f"concentration {prob}: no SettingWithCopyWarning", not sw)

mo = AppTest.from_file(V + "monthly.py", default_timeout=60).run()
check("monthly: 15 normal months caption", "the 15 months outside" in txt(mo))
mo.button_group[0].set_value("black_friday_2017").run()
check("monthly: deltas vs 15 normal months", "versus the 15 normal months" in txt(mo))
bt = txt(AppTest.from_file(V + "backtest.py", default_timeout=60).run())
check("backtest: 'Same 337 sellers'", "Same 337 sellers" in bt)
# ---- 2026-11-27: 긴 지표 값을 두 지표로 분리, Overview 하단 제작자 링크 ----
ov_at = AppTest.from_file(V + "overview.py", default_timeout=60).run()
ov_metrics = {m.label: m.value for m in ov_at.metric}
check("overview: finding 2 split into SP / non-SP metrics",
      ov_metrics.get("SP sellers") == "9.67%" and ov_metrics.get("non-SP sellers") == "5.84%")
dl_metrics = {m.label: m.value for m in AppTest.from_file(V + "delay.py", default_timeout=60).run().metric}
check("delay: cross-state split into SP / non-SP metrics",
      dl_metrics.get("SP sellers") == "9.67%" and dl_metrics.get("non-SP sellers") == "5.84%")
for page, at_ in [("overview", ov_at)] + [(p, AppTest.from_file(V + f"{p}.py", default_timeout=60).run())
                                          for p in ["monthly", "concentration", "delay", "backtest"]]:
    long_vals = [f"{m.label}={m.value}" for m in at_.metric if len(str(m.value)) > 12 or " vs " in str(m.value)]
    check(f"{page}: no long metric values {long_vals}", not long_vals)
footer = ov_at.caption[-1].value
check("overview: footer 'Built by Jaehee Cho · GitHub · LinkedIn'",
      footer.startswith("Built by Jaehee Cho · [GitHub](https://github.com/jaehee-cho-0121/olist-seller-quality-monitoring)")
      and "[LinkedIn](https://www.linkedin.com/in/jaehee-cho-j0y)" in footer)

print("\nTOTAL FAILS:", len(fails))
sys.exit(1 if fails else 0)
