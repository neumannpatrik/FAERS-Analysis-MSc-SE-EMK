"""
Ellenőrzi, hogy a ref_covid_focus_drugs.csv hatóanyag-nevei előfordulnak-e
a FAERS drug táblában (prod_ai, drugname) — részszöveg egyezés, kis/nagybetű nélkül.

Futtatás (projektgyökérből):
  python analysis/01_Database_Building/scripts/check_focus_substances_in_faers.py
  python analysis/01_Database_Building/scripts/check_focus_substances_in_faers.py --db path/to/faers.duckdb
"""

from __future__ import annotations

import argparse
import csv
import sys
from pathlib import Path

# A CSV-ben rövidített / magyar helyesíráshoz közeli nevek → INN-hez közeli változatok is
NAME_ALIASES: dict[str, list[str]] = {
    # INN nem mindig szerepel; FAERS-ben gyakran kereskedelmi név (USA/Korea)
    "Regdanvimab": ["Regdanvimab", "REGKIRONA", "regkirona"],
    "Hydroxychloroquin": ["Hydroxychloroquin", "Hydroxychloroquine"],
    "Fluoxetin": ["Fluoxetin", "Fluoxetine"],
    "Azelasztin": ["Azelasztin", "Azelastine"],
    "Dexamethason": ["Dexamethason", "Dexamethasone"],
    "Prednisolon": ["Prednisolon", "Prednisolone"],
    "Methylprednisolon": ["Methylprednisolon", "Methylprednisolone"],
    "Chloroquin": ["Chloroquin", "Chloroquine"],
}


def find_default_db() -> Path | None:
    here = Path(__file__).resolve().parent.parent.parent
    for p in (here / "processed" / "faers.duckdb", here.parent / "processed" / "faers.duckdb"):
        if p.is_file():
            return p
    return None


def load_substances(csv_path: Path) -> list[str]:
    out: list[str] = []
    with open(csv_path, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            s = (row.get("substance_name") or "").strip()
            if s:
                out.append(s)
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description="Hatóanyag-lista vs FAERS drug tábla")
    ap.add_argument(
        "--db",
        type=Path,
        default=None,
        help="faers.duckdb útvonal (alapértelmezés: processed/faers.duckdb)",
    )
    ap.add_argument(
        "--csv",
        type=Path,
        default=Path(__file__).resolve().parent / "data" / "ref_covid_focus_drugs.csv",
        help="Hatóanyag CSV (substance_name oszlop)",
    )
    args = ap.parse_args()

    db = args.db or find_default_db()
    if db is None or not db.is_file():
        print(
            "Nem található faers.duckdb (processed/faers.duckdb). "
            "Add meg: --db útvonal, vagy építsd fel: python analysis/01_Database_Building/scripts/build_faers_duckdb.py ...",
            file=sys.stderr,
        )
        return 1

    try:
        import duckdb
    except ImportError:
        print("Telepítsd: pip install duckdb", file=sys.stderr)
        return 1

    csv_path = args.csv
    if not csv_path.is_file():
        print(f"CSV nem található: {csv_path}", file=sys.stderr)
        return 1

    substances = load_substances(csv_path)
    con = duckdb.connect(str(db), read_only=True)

    # Oszlopok ellenőrzése
    cols = {r[0].lower() for r in con.execute("DESCRIBE drug").fetchall()}
    if "prod_ai" not in cols or "drugname" not in cols:
        print("A drug táblában hiányzik prod_ai vagy drugname.", file=sys.stderr)
        return 1

    n_drug = con.execute("SELECT COUNT(*) FROM drug").fetchone()[0]
    print(f"Adatbázis: {db}")
    print(f"drug sorok száma: {n_drug:,}")
    print(f"CSV hatóanyagok: {len(substances)} db\n")

    print(f"{'Hatóanyag (CSV)':<28} {'Találat':<10} {'Sorok':>12} {'Esetek (becsült)':>16}")
    print("-" * 72)

    for raw in substances:
        variants = NAME_ALIASES.get(raw, [raw])
        best_rows = 0
        best_cases = 0
        matched = False
        used_pattern = ""

        for v in variants:
            pat = v.strip().lower()
            if not pat:
                continue
            q = """
            SELECT COUNT(*) AS n_rows,
                   COUNT(DISTINCT primaryid) AS n_cases
            FROM drug
            WHERE (
              LOWER(TRIM(COALESCE(prod_ai, ''))) LIKE '%' || ? || '%'
              OR LOWER(TRIM(COALESCE(drugname, ''))) LIKE '%' || ? || '%'
            )
            """
            n_rows, n_cases = con.execute(q, [pat, pat]).fetchone()
            if n_rows and n_rows > best_rows:
                best_rows = n_rows
                best_cases = n_cases
                matched = True
                used_pattern = v

        flag = "igen" if matched else "NEM"
        note = raw if not matched or used_pattern == raw else f"{raw} (mint: {used_pattern})"
        print(f"{note:<28} {flag:<10} {best_rows:>12,} {best_cases:>16,}")

    print("\nMegjegyzés: „Találat” = van legalább egy drug sor, ahol a prod_ai vagy drugname")
    print("szöveg tartalmazza a hatóanyag nevet (részszöveg, nem ATC-alapú egyezés).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
