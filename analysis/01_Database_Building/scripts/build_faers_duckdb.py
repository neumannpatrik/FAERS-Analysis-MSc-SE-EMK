#!/usr/bin/env python3
"""
FAERS ASCII Parquet -> processed/faers.duckdb
-------------------------------------------
A negyedéves mappákban lévő demo, drug, reac, outc, indi, ther, rpsr Parquet-ekből
egy DuckDB adatbázis. Több negyedév: UNION ALL + ideiglenes _quarter; a gyerek táblákban
minden Parquet-sor bekerül (nincs szűrés a demó rekordokra) — a tárolt tartalom megegyezik
az egyes negyedéves Parquet fájlok uniójával.

Használat:
  python analysis/01_Database_Building/scripts/build_faers_duckdb.py
  python analysis/01_Database_Building/scripts/build_faers_duckdb.py --processed processed --quarters 2020Q4

Lekérdezés:
  duckdb processed/faers.duckdb "SELECT COUNT(*) FROM demo"

A build végén lefut az `apply_faers_clean_views.py` (tisztított nézetek + `ref_covid_focus_drugs`).
Kézzel: `python analysis/01_Database_Building/scripts/apply_faers_clean_views.py` (zárd a notebookot, ha „file in use”).
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

import duckdb

# Alapértelmezett negyedévek (bővíthető, ha új Parquet kerül processed/<Q>/ alá)
DEFAULT_QUARTERS = ["2020Q4"]

ASCII_TABLES = ("demo", "drug", "reac", "outc", "indi", "ther", "rpsr")


def _sql_path(fp: Path) -> str:
    return str(fp.resolve()).replace("\\", "/").replace("'", "''")


def build_union_all(processed_dir: Path, quarters: list[str], table: str) -> str:
    parts = []
    for q in quarters:
        fp = processed_dir / q / f"{table}.parquet"
        if fp.is_file():
            parts.append(f"SELECT '{q}' AS _quarter, * FROM read_parquet('{_sql_path(fp)}')")
    if not parts:
        raise FileNotFoundError(f"Nincs {table}.parquet a megadott negyedévekben: {processed_dir}")
    return " UNION ALL ".join(parts)


def main() -> int:
    p = argparse.ArgumentParser(description="FAERS ASCII Parquet -> faers.duckdb (demo, drug, ...).")
    p.add_argument(
        "--processed",
        type=Path,
        default=None,
        help="processed mappa (alapértelmezés: ./processed)",
    )
    p.add_argument(
        "--db",
        type=Path,
        default=None,
        help="Kimeneti .duckdb (alapértelmezés: <processed>/faers.duckdb)",
    )
    p.add_argument(
        "--quarters",
        nargs="*",
        default=None,
        help="Negyedévek (pl. 2020Q4 2021Q1). Ha nincs megadva: DEFAULT_QUARTERS, ha az üres lenne, scan processed/*/",
    )
    p.add_argument(
        "--memory-limit",
        default=None,
        metavar="SIZE",
        help="DuckDB SET memory_limit (pl. 16GiB).",
    )
    args = p.parse_args()

    # Repo gyökér a scripts mappától három szinttel feljebb.
    base = Path(__file__).resolve().parent.parent.parent
    processed = args.processed
    if processed is None:
        processed = base / "processed"
    processed = processed.resolve()
    if not processed.is_dir():
        print("Nem található processed mappa.", file=sys.stderr)
        return 1

    quarters = args.quarters
    if not quarters:
        quarters = [d.name for d in sorted(processed.iterdir()) if d.is_dir() and (d / "demo.parquet").is_file()]
        if not quarters:
            quarters = list(DEFAULT_QUARTERS)

    missing = []
    for q in quarters:
        if not (processed / q / "demo.parquet").is_file():
            missing.append(q)
    if missing:
        print(f"Hiányzó demo.parquet: {missing}", file=sys.stderr)
        return 1

    db_path = args.db if args.db is not None else processed / "faers.duckdb"
    db_path.parent.mkdir(parents=True, exist_ok=True)

    print(f"processed: {processed}")
    print(f"negyedévek: {quarters}")
    print(f"adatbázis: {db_path}")
    print("Felépítés…")

    con = duckdb.connect(str(db_path))
    if args.memory_limit and "%" not in args.memory_limit:
        con.execute(f"SET memory_limit='{args.memory_limit}'")

    u_demo = build_union_all(processed, quarters, "demo")
    con.execute(f"CREATE OR REPLACE VIEW _demo_union AS ({u_demo})")
    con.execute("""
    CREATE OR REPLACE TABLE demo AS
    SELECT * FROM _demo_union
    """)
    con.execute("DROP VIEW IF EXISTS _demo_union")

    for tbl in ("drug", "reac", "outc", "indi", "ther", "rpsr"):
        u = build_union_all(processed, quarters, tbl)
        con.execute(f"CREATE OR REPLACE VIEW _{tbl}_union AS ({u})")
        con.execute(f"""
        CREATE OR REPLACE TABLE {tbl} AS
        SELECT * FROM _{tbl}_union
        """)
        con.execute(f"ALTER TABLE {tbl} DROP COLUMN _quarter")
        con.execute(f"DROP VIEW IF EXISTS _{tbl}_union")

    con.execute("ALTER TABLE demo DROP COLUMN _quarter")

    stats = []
    for tbl in ASCII_TABLES:
        n = con.execute(f"SELECT COUNT(*) FROM {tbl}").fetchone()[0]
        stats.append((tbl, n))

    print("Kész.")
    for tbl, n in stats:
        print(f"  {tbl}: {n:,} sor")
    print()
    print("Példa:")
    print(f'  duckdb "{db_path}" "SELECT ascii_period, COUNT(*) FROM demo GROUP BY 1"')

    con.close()

    apply_py = Path(__file__).resolve().parent / "apply_faers_clean_views.py"
    if apply_py.is_file():
        print("Tisztított nézetek + ref_covid_focus_drugs…")
        r = subprocess.run(
            [sys.executable, str(apply_py), "--db", str(db_path)],
            capture_output=True,
            text=True,
        )
        if r.stdout:
            print(r.stdout.rstrip())
        if r.returncode != 0:
            if r.stderr:
                print(r.stderr, file=sys.stderr)
            print("Figyelmeztetés: apply_faers_clean_views.py nem futott le sikeresen.", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
