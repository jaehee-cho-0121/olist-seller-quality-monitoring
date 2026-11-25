"""sql/ 폴더의 .sql 파일을 실행하고 결과를 outputs/ 에 CSV로 저장한다.

규칙: 쿼리 바로 위 주석에 '-- @output: 파일이름' 이 있으면
      그 쿼리의 결과를 outputs/파일이름.csv 로 저장하고 화면에도 출력한다.
      (CREATE VIEW 처럼 결과가 없는 문장은 실행만 한다.)

사용법 (프로젝트 루트에서):  python scripts/run_sql.py sql/01_data_quality.sql
"""
import csv
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DB = ROOT / "data" / "olist.db"
OUT = ROOT / "outputs"
MAX_PRINT = 40  # 화면에는 앞쪽 40행까지만 보여준다 (CSV에는 전체 저장)


def split_statements(text: str):
    """줄 단위로 모으다가 SQL 문장 하나가 완성되면(세미콜론까지) 내보낸다.
    sqlite3.complete_statement는 주석/문자열 안의 ';'를 문장 끝으로 착각하지 않는다."""
    buf = []
    for line in text.splitlines(keepends=True):
        buf.append(line)
        stmt = "".join(buf)
        if sqlite3.complete_statement(stmt):
            yield stmt
            buf = []


def output_name(stmt: str):
    for line in stmt.splitlines():
        line = line.strip()
        if line.startswith("-- @output:"):
            return line.split(":", 1)[1].strip()
    return None


def main() -> None:
    sql_path = Path(sys.argv[1])
    OUT.mkdir(exist_ok=True)
    con = sqlite3.connect(DB)

    for stmt in split_statements(sql_path.read_text(encoding="utf-8")):
        cur = con.execute(stmt)
        name = output_name(stmt)
        if cur.description is None or name is None:
            continue
        header = [d[0] for d in cur.description]
        rows = cur.fetchall()
        with open(OUT / f"{name}.csv", "w", encoding="utf-8", newline="") as f:
            w = csv.writer(f)
            w.writerow(header)
            w.writerows(rows)

        print(f"\n=== {name}  ({len(rows)} rows) ===")
        print(" | ".join(header))
        for r in rows[:MAX_PRINT]:
            print(" | ".join("NULL" if v is None else str(v) for v in r))
        if len(rows) > MAX_PRINT:
            print(f"... ({len(rows) - MAX_PRINT} more rows in outputs/{name}.csv)")

    con.commit()
    con.close()


if __name__ == "__main__":
    main()
