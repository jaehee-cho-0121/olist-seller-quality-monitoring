"""Altair 차트 공통 함수.

색 규칙
- 계열 색은 고정 순서: 1번 파랑, 2번 주황 (SP = 파랑, 비SP = 주황으로 모든 페이지에서 같게)
- 축은 하나만 (단위가 다른 지표는 차트를 나눔)
- 선 2px, 막대 끝 둥글게 4px, 마우스를 올리면 값 표시(tooltip)
"""
import altair as alt
import pandas as pd

BLUE = "#2a78d6"
ORANGE = "#eb6834"
AQUA = "#1baf7a"
BAND_GRAY = "#8c8c8c"

SERIES_COLORS = [BLUE, ORANGE, AQUA]
GROUP_COLORS = {"SP": BLUE, "non-SP": ORANGE}


def color_scale(domain: list[str]) -> alt.Scale:
    """계열 이름 순서대로 고정 색을 붙인다 (필터로 계열 수가 바뀌어도 색이 안 바뀜)."""
    return alt.Scale(domain=domain, range=SERIES_COLORS[: len(domain)])


def period_bands(periods: pd.DataFrame) -> alt.LayerChart:
    """이상 구간(normal 이 아닌 구간)을 회색 배경으로 칠하고 위에 이름을 단다."""
    bands = periods[periods["period_tag"] != "normal"].copy()
    bands["start"] = pd.to_datetime(bands["first_month"] + "-01")
    # 마지막 달의 끝까지 칠하기 위해 다음 달 1일을 끝으로 둔다
    bands["end"] = pd.to_datetime(bands["last_month"] + "-01") + pd.offsets.MonthBegin(1)
    bands["label"] = bands["period_tag"].map(
        {"early_2017": "Early 2017", "black_friday_2017": "Black Friday",
         "delivery_disruption_2018": "Disruption"}
    )
    rect = alt.Chart(bands).mark_rect(color=BAND_GRAY, opacity=0.15).encode(
        x="start:T", x2="end:T",
        tooltip=[alt.Tooltip("label:N", title="Period"),
                 alt.Tooltip("first_month:N", title="From"),
                 alt.Tooltip("last_month:N", title="To")],
    )
    text = alt.Chart(bands).mark_text(
        align="left", baseline="top", dx=3, dy=3, fontSize=11, opacity=0.7
    ).encode(x="start:T", y=alt.value(0), text="label:N")
    return rect + text


def monthly_lines(
    df: pd.DataFrame,
    value_col: str,
    series_col: str | None,
    y_title: str,
    periods: pd.DataFrame | None = None,
    extra_tooltip: list | None = None,
    height: int = 280,
    domain: list[str] | None = None,
    colors: dict | None = None,
    value_format: str = ".2f",
) -> alt.LayerChart:
    """월별 선 그래프 + 마우스를 올린 달의 세로선 1개·점·tooltip (+ 선택: 이상 구간 배경).

    세로선은 '한 달 = 한 행'으로 펼친 표(wide)에서 그린다. 계열이 여러 개여도 선은 하나이고,
    tooltip 에 그 달의 모든 계열 값이 같이 나온다 (extra_tooltip 도 계열별로 펼침)."""
    hover = alt.selection_point(fields=["month"], nearest=True, on="pointerover", empty=False)
    x = alt.X("month:T", title=None, axis=alt.Axis(format="%Y-%m", labelAngle=0, tickCount=10))
    y = alt.Y(f"{value_col}:Q", title=y_title)

    # tooltip 항목: (컬럼, 제목, 숫자 형식)
    specs = [(value_col, y_title, value_format)]
    for t in extra_tooltip or []:
        d = t.to_dict()
        specs.append((d["field"], d.get("title", d["field"]), d.get("format")))

    def tip(col: str, title: str, fmt: str | None) -> alt.Tooltip:
        return alt.Tooltip(f"{col}:Q", title=title, format=fmt) if fmt else alt.Tooltip(f"{col}:Q", title=title)

    wide = df[["month", "purchase_month"]].drop_duplicates("month").sort_values("month").reset_index(drop=True)
    tooltip = [alt.Tooltip("purchase_month:N", title="Month")]
    if series_col:
        domain = domain or list(df[series_col].drop_duplicates())
        scale = (alt.Scale(domain=domain, range=[colors[d] for d in domain])
                 if colors else color_scale(domain))
        color = alt.Color(f"{series_col}:N", scale=scale,
                          legend=alt.Legend(title=None, orient="top", labelLimit=0))
        # 계열 이름에 공백·기호가 있어 컬럼 이름은 s{i}_f{j} 로 두고 제목에 계열 이름을 붙인다
        for i, s in enumerate(domain):
            sub = df[df[series_col] == s].set_index("month")
            for j, (col, title, fmt) in enumerate(specs):
                name = f"s{i}_f{j}"
                wide[name] = wide["month"].map(sub[col])
                # 부가 항목이 없으면 계열 이름만, 있으면 "계열: 항목" 으로 구분
                tooltip.append(tip(name, f"{s}: {title}" if len(specs) > 1 else s, fmt))
    else:
        color = alt.value(BLUE)
        for col, title, fmt in specs:
            wide[col] = df.set_index("month").loc[wide["month"], col].to_numpy()
            tooltip.append(tip(col, title, fmt))

    base = alt.Chart(df).encode(x=x, y=y, color=color)
    line = base.mark_line(strokeWidth=2)
    dots = base.mark_point(size=64, filled=True).encode(
        opacity=alt.condition(hover, alt.value(1), alt.value(0))
    )
    # 달마다 세로선 1개: 마우스 감지(nearest)와 tooltip 을 여기서 담당
    rule = alt.Chart(wide).mark_rule(color=BAND_GRAY, strokeWidth=1.5).encode(
        x="month:T", opacity=alt.condition(hover, alt.value(0.6), alt.value(0)), tooltip=tooltip,
    ).add_params(hover)

    layers = [line, dots, rule]
    if periods is not None:
        layers.insert(0, period_bands(periods))
    return alt.layer(*layers).properties(height=height)


def hbar(
    df: pd.DataFrame,
    label_col: str,
    value_col: str,
    x_title: str,
    tooltip: list,
    color_col: str | None = None,
    color_domain: list[str] | None = None,
    sort_desc: bool = True,
    ref_value: float | None = None,
    ref_label: str = "",
    label_format: str | None = None,
) -> alt.LayerChart:
    """가로 막대 (순위표용). ref_value 가 있으면 기준선(예: 플랫폼 평균)을 그린다.
    label_format(예: ".2f")을 주면 막대 끝에 값 라벨을 단다 (음수 막대는 왼쪽 끝)."""
    sort = "-x" if sort_desc else "x"
    if color_col:
        color = alt.Color(f"{color_col}:N", scale=color_scale(color_domain),
                          legend=alt.Legend(title=None, orient="top", labelLimit=0))
    else:
        color = alt.value(BLUE)
    y = alt.Y(f"{label_col}:N", sort=sort, title=None, axis=alt.Axis(labelOverlap=False))
    x_scale = alt.Undefined
    if label_format:
        # 라벨이 차트 밖으로 잘리지 않게 축 끝에 여유(15%)를 둔다
        lo, hi = min(0.0, df[value_col].min()), max(0.0, df[value_col].max())
        span = (hi - lo) or 1.0
        x_scale = alt.Scale(domain=[lo - (0.15 * span if lo < 0 else 0), hi + 0.15 * span])
    bars = alt.Chart(df).mark_bar(cornerRadiusEnd=4, height={"band": 0.75}).encode(
        y=y,
        x=alt.X(f"{value_col}:Q", title=x_title, scale=x_scale),
        color=color,
        tooltip=tooltip,
    )
    layers = [bars]
    if label_format:
        # Vega-Lite 의 align 은 인코딩이 안 돼서 양수·음수 라벨을 따로 그린다
        for cond, align, dx in [(f"datum['{value_col}'] >= 0", "left", 4), (f"datum['{value_col}'] < 0", "right", -4)]:
            layers.append(alt.Chart(df).transform_filter(cond).mark_text(
                align=align, baseline="middle", dx=dx, fontSize=11, color="#333333"
            ).encode(y=y, x=f"{value_col}:Q", text=alt.Text(f"{value_col}:Q", format=label_format)))
    if ref_value is not None:
        ref = pd.DataFrame({"v": [ref_value], "t": [ref_label]})
        layers.append(alt.Chart(ref).mark_rule(color=BAND_GRAY, strokeDash=[4, 3], strokeWidth=1.5)
                      .encode(x="v:Q", tooltip=[alt.Tooltip("t:N", title=""),
                                                alt.Tooltip("v:Q", title="Value")]))
    return alt.layer(*layers).properties(height=max(160, 26 * len(df)))
