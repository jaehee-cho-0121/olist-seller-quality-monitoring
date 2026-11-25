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
    sqlite3.complete_statement는 주석/문자열 안의 ';'를 문장 끝으로 착각하지 않는다.
    파일 끝에 ';' 없이 남은 SQL이 있으면 조용히 버리지 않고 에러를 낸다."""
    buf = []
    for line in text.splitlines(keepends=True):
        buf.append(line)
        stmt = "".join(buf)
        if sqlite3.complete_statement(stmt):
            yield stmt
            buf = []
    if not is_comment_only("".join(buf)):
        raise SystemExit("에러: 파일 끝에 ';'로 끝나지 않은 SQL 문장이 있습니다 (실행되지 않음).")


def is_comment_only(text: str) -> bool:
    """빈 줄과 '--' 주석만 있으면 True."""
    return all(not line.strip() or line.strip().startswith("--") for line in text.splitlines())


def output_name(stmt: str):
    for line in stmt.splitlines():
        line = line.strip()
        if line.startswith("-- @output:"):
            return line.split(":", 1)[1].strip()
    return None


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("사용법: python scripts/run_sql.py sql/<파일>.sql")
    sql_path = Path(sys.argv[1])
    if not sql_path.is_file():
        raise SystemExit(f"에러: SQL 파일이 없습니다: {sql_path}")
    # sqlite3.connect 는 파일이 없으면 빈 DB를 새로 만든다 → 'no such table' 대신 원인을 바로 알려준다
    if not DB.is_file():
        raise SystemExit(f"에러: DB가 없습니다: {DB}\n먼저 python scripts/load_db.py 를 실행하세요.")
    # 문장을 먼저 모두 나눠 둔다 → 끝에 ';' 빠진 문장이 있으면 아무것도 실행하기 전에 멈춤
    statements = list(split_statements(sql_path.read_text(encoding="utf-8")))
    OUT.mkdir(exist_ok=True)
    con = sqlite3.connect(DB)

    for stmt in statements:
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
