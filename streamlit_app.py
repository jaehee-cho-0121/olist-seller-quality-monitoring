"""Olist 셀러 품질 위험 모니터링 대시보드 (7단계) — 진입 파일.

실행 (프로젝트 루트에서):  streamlit run streamlit_app.py
페이지는 dashboard/views/ 에 하나씩 있고, 모두 outputs/ 의 집계 CSV만 읽는다.
"""
import streamlit as st

st.set_page_config(page_title="Olist Seller Quality Monitoring", layout="wide")

pages = [
    st.Page("dashboard/views/overview.py", title="Overview", default=True),
    st.Page("dashboard/views/monthly.py", title="Monthly KPIs"),
    st.Page("dashboard/views/concentration.py", title="Concentration"),
    st.Page("dashboard/views/delay.py", title="Delay vs Reviews"),
    st.Page("dashboard/views/backtest.py", title="Risk-Seller Backtest"),
]
st.navigation(pages).run()
