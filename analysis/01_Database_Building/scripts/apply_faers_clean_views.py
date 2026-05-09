#!/usr/bin/env python3
"""
FAERS tisztított nézetek + ref_covid_focus_drugs tábla a faers.duckdb-ben.

  python analysis/01_Database_Building/scripts/apply_faers_clean_views.py
  python analysis/01_Database_Building/scripts/apply_faers_clean_views.py --db path/to/faers.duckdb

SQL: analysis/01_Database_Building/scripts/sql/faers_clean_views.sql (szövegmezők: NULL/üres -> N/A, egyébként TRIM / eredeti érték)
CSV: analysis/01_Database_Building/scripts/data/ref_covid_focus_drugs.csv, ref_value_labels_hu.csv, ref_column_labels_hu.csv
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import duckdb


def _sql_path_literal(fp: Path) -> str:
    return str(fp.resolve()).replace("\\", "/").replace("'", "''")


def apply(db_path: Path) -> None:
    base = Path(__file__).resolve().parent
    root = base.parent
    csv_fp = base / "data" / "ref_covid_focus_drugs.csv"
    csv_val = base / "data" / "ref_value_labels_hu.csv"
    csv_col = base / "data" / "ref_column_labels_hu.csv"
    sql_fp = base / "sql" / "faers_clean_views.sql"

    if not db_path.is_file():
        print(f"Nincs adatbázis: {db_path}", file=sys.stderr)
        raise SystemExit(1)
    if not csv_fp.is_file():
        print(f"Hiányzik: {csv_fp}", file=sys.stderr)
        raise SystemExit(1)
    if not csv_val.is_file():
        print(f"Hiányzik: {csv_val}", file=sys.stderr)
        raise SystemExit(1)
    if not csv_col.is_file():
        print(f"Hiányzik: {csv_col}", file=sys.stderr)
        raise SystemExit(1)
    if not sql_fp.is_file():
        print(f"Hiányzik: {sql_fp}", file=sys.stderr)
        raise SystemExit(1)

    con = duckdb.connect(str(db_path))
    try:
        pcsv = _sql_path_literal(csv_fp)
        con.execute(f"""
        CREATE OR REPLACE TABLE ref_covid_focus_drugs AS
        SELECT * FROM read_csv_auto('{pcsv}', header = true, delim = ',', quote = '"', escape = '"', all_varchar = true)
        """)
        pv = _sql_path_literal(csv_val)
        pc = _sql_path_literal(csv_col)
        con.execute(f"""
        CREATE OR REPLACE TABLE ref_value_labels_hu AS
        SELECT * FROM read_csv_auto('{pv}', header = true, delim = ',', quote = '"', escape = '"', all_varchar = true)
        """)
        con.execute(f"""
        CREATE OR REPLACE TABLE ref_column_labels_hu AS
        SELECT * FROM read_csv_auto('{pc}', header = true, delim = ',', quote = '"', escape = '"', all_varchar = true)
        """)
        sql_text = sql_fp.read_text(encoding="utf-8")
        con.execute(sql_text)
        n_ref = con.execute("SELECT COUNT(*) FROM ref_covid_focus_drugs").fetchone()[0]
        n_v = con.execute("SELECT COUNT(*) FROM ref_value_labels_hu").fetchone()[0]
        n_c = con.execute("SELECT COUNT(*) FROM ref_column_labels_hu").fetchone()[0]
        print(f"ref_covid_focus_drugs: {n_ref} sor")
        print(f"ref_value_labels_hu: {n_v} sor")
        print(f"ref_column_labels_hu: {n_c} sor")
        for v in ("demo_clean", "drug_clean", "reac_clean", "outc_clean"):
            n = con.execute(f"SELECT COUNT(*) FROM {v}").fetchone()[0]
            print(f"{v}: {n:,} sor")
    finally:
        con.close()


def main() -> int:
    p = argparse.ArgumentParser(description="FAERS nézetek és referenciatábla alkalmazása.")
    p.add_argument(
        "--db",
        type=Path,
        default=None,
        help="faers.duckdb (alapértelmezés: <projekt>/processed/faers.duckdb)",
    )
    args = p.parse_args()
    root = Path(__file__).resolve().parent.parent.parent
    db = args.db
    if db is None:
        db = root / "processed" / "faers.duckdb"
        if not db.is_file():
            db = root.parent / "processed" / "faers.duckdb"
    apply(db.resolve())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
