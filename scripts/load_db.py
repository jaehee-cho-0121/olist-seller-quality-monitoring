"""CSV 원본(data/raw)을 SQLite DB(data/olist.db)로 적재한다.

- 테이블 정의는 sql/00_schema.sql 을 그대로 실행한다.
- 빈 문자열("")은 NULL로 바꿔 넣는다. → SQL에서 IS NULL 로 결측을 셀 수 있게.
- 적재 후 CSV 행 수와 DB 행 수를 비교해 출력한다.
- 실행할 때마다 DB를 새로 만든다. (DB는 언제든 CSV에서 재생성 가능한 산출물)

사용법 (프로젝트 루트에서):  python scripts/load_db.py
"""
import csv
import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
DB = ROOT / "data" / "olist.db"
SCHEMA = ROOT / "sql" / "00_schema.sql"

# 테이블명 : 원본 CSV 파일명
TABLES = {
    "customers": "olist_customers_dataset.csv",
    "geolocation": "olist_geolocation_dataset.csv",
    "orders": "olist_orders_dataset.csv",
    "order_items": "olist_order_items_dataset.csv",
    "order_payments": "olist_order_payments_dataset.csv",
    "order_reviews": "olist_order_reviews_dataset.csv",
    "products": "olist_products_dataset.csv",
    "sellers": "olist_sellers_dataset.csv",
    "category_translation": "product_category_name_translation.csv",
}


def main() -> None:
    if DB.exists():
        DB.unlink()
    con = sqlite3.connect(DB)
    con.executescript(SCHEMA.read_text(encoding="utf-8"))

    for table, fname in TABLES.items():
        # utf-8-sig: 파일 맨 앞에 BOM이 있어도 헤더가 깨지지 않게.
        # csv 모듈은 따옴표 안의 줄바꿈(리뷰 본문)을 한 칸으로 올바르게 읽는다.
        with open(RAW / fname, encoding="utf-8-sig", newline="") as f:
            reader = csv.reader(f)
            header = next(reader)
            rows = [[v if v != "" else None for v in row] for row in reader]

        cols = ", ".join(header)  # CSV 헤더와 스키마 컬럼명이 다르면 여기서 에러가 난다
        placeholders = ", ".join("?" * len(header))
        con.executemany(f"INSERT INTO {table} ({cols}) VALUES ({placeholders})", rows)

        n_db = con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
        status = "OK" if n_db == len(rows) else "MISMATCH"
        print(f"{table:22s} csv_rows={len(rows):>9,}  db_rows={n_db:>9,}  {status}")

    con.commit()
    con.close()
    print(f"\nDB 생성 완료: {DB}")


if __name__ == "__main__":
    main()
