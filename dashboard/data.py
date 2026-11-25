"""대시보드 데이터 로더.

원칙: 대시보드는 outputs/ 의 집계 CSV(s2_~s5_)만 읽는다.
DB(data/olist.db)나 원본 CSV(data/raw/)는 절대 읽지 않는다 → 공개 배포해도 원본이 나가지 않음.
"""
from math import comb
from pathlib import Path

import pandas as pd
import streamlit as st

OUTPUTS = Path(__file__).resolve().parent.parent / "outputs"

# 대시보드용 파일 접두어 (dq/di/cv/qa/dec 는 QA·결정용이라 화면에 쓰지 않음)
ALLOWED_PREFIXES = ("s2_", "s3_", "s4_", "s5_")

# 이상 구간 이름 → 화면 표시용 영어 이름
PERIOD_LABELS = {
    "normal": "Normal months",
    "early_2017": "Early 2017",
    "black_friday_2017": "Black Friday 2017",
    "delivery_disruption_2018": "Delivery disruption 2018",
}


@st.cache_data
def load(name: str) -> pd.DataFrame:
    """outputs/<name>.csv 를 읽는다. 허용된 접두어가 아니면 거부."""
    if not name.startswith(ALLOWED_PREFIXES):
        raise ValueError(f"dashboard may only read s2_..s5_ outputs, got {name!r}")
    df = pd.read_csv(OUTPUTS / f"{name}.csv")
    # 구매월은 문자열(YYYY-MM) → 차트용 날짜(그 달 1일)를 따로 만든다
    if "purchase_month" in df.columns:
        df["month"] = pd.to_datetime(df["purchase_month"] + "-01")
    return df


def fisher_two_sided(a: int, b: int, c: int, d: int) -> float:
    """2x2 표 [[a, b], [c, d]] 의 Fisher 정확 검정 양측 p값.
    (scipy.stats.fisher_exact 와 같은 방식: 관측 표 확률 이하인 표들의 확률 합)
    예: 오탐률 비교면 a=SP 오탐, b=SP 정상 판정, c=비SP 오탐, d=비SP 정상 판정."""
    row1, row2, col1 = a + b, c + d, a + c
    n = row1 + row2
    denom = comb(n, col1)

    def prob(x: int) -> float:
        return comb(row1, x) * comb(row2, col1 - x) / denom

    p_obs = prob(a)
    lo, hi = max(0, col1 - row2), min(row1, col1)
    # 부동소수점 오차를 감안해 관측 확률보다 아주 조금 큰 것까지 포함
    return sum(p for p in (prob(x) for x in range(lo, hi + 1)) if p <= p_obs * (1 + 1e-7))
