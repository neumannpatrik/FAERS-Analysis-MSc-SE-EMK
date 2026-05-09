#!/usr/bin/env python3
"""
FDA FAERS negyedéves ASCII ($-elválasztott) -> Parquet.

Bemenet (egy vagy több negyedév):
  - Pontos ASCII mappa: --ascii-dir (többször megadható).
  - Automatikus felfedezés: --scan-root (pl. datalibs) - minden faers_ascii_* csomag
    alatti ASCII/ascii mappa.

Szűrők (csak --scan-root mellett):
  - --year 2026  -> csak az adott év negyedei (2026Q1 ... 2026Q4)
  - --period 2020Q4  -> csak egy konkrét negyedév

Kimenet: processed/<YYYY>Q<N>/ - demo.parquet, drug.parquet, ...

Példák:
  python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py \\
    --ascii-dir datalibs/faers_ascii_2020Q4/ASCII --output-dir processed

  python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py \\
    --ascii-dir datalibs/a/ASCII --ascii-dir datalibs/b/ASCII --output-dir processed

  python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --output-dir processed

  python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --year 2026 --output-dir processed

  python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --period 2025Q3 --output-dir processed
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

import pandas as pd

FILE_PREFIXES = (
    ("DEMO", "demo"),
    ("DRUG", "drug"),
    ("REAC", "reac"),
    ("OUTC", "outc"),
    ("INDI", "indi"),
    ("THER", "ther"),
    ("RPSR", "rpsr"),
)


def _read_ascii_table(path: Path) -> pd.DataFrame:
    return pd.read_csv(
        path,
        sep="$",
        dtype=str,
        encoding="utf-8",
        encoding_errors="replace",
        keep_default_na=False,
        na_filter=False,
    )


def _period_from_filename(name: str) -> str | None:
    """Pl. DEMO20Q4.txt -> 2020Q4."""
    m = re.search(r"(\d{2})Q([1-4])", name, re.I)
    if not m:
        return None
    yy, q = m.group(1), m.group(2)
    return f"20{yy}Q{q}"


def _add_reaction_seq(df: pd.DataFrame) -> pd.DataFrame:
    if df.empty:
        df = df.copy()
        df["reaction_seq"] = pd.Series(dtype=str)
        return df
    out = df.copy()
    out["_k"] = out.groupby(["primaryid", "caseid"], sort=False).cumcount() + 1
    out["reaction_seq"] = out["_k"].astype(str)
    out = out.drop(columns=["_k"])
    cols = [c for c in out.columns if c != "reaction_seq"]
    insert_at = cols.index("pt") if "pt" in cols else len(cols)
    cols = cols[:insert_at] + ["reaction_seq"] + cols[insert_at:]
    return out[cols]


def _resolve_ascii_subdir(package_or_ascii: Path) -> Path | None:
    """Ha közvetlenül az ASCII mappa: DEMO*.txt itt. Ha a faers_ascii_* gyökér: ASCII/ascii almappa."""
    if list(package_or_ascii.glob("DEMO*.txt")):
        return package_or_ascii.resolve()
    for sub in ("ASCII", "ascii"):
        cand = package_or_ascii / sub
        if cand.is_dir() and list(cand.glob("DEMO*.txt")):
            return cand.resolve()
    return None


def discover_quarters(scan_root: Path) -> list[tuple[Path, str]]:
    """
    scan_root alatt faers_ascii_* mappák; mindegyikben ASCII vagy ascii almappa DEMO*.txt-vel.
    Vissza: (ascii_dir, period) párok, period a DEMO fájlnévből.
    """
    out: list[tuple[Path, str]] = []
    if not scan_root.is_dir():
        return out
    for child in sorted(scan_root.iterdir()):
        if not child.is_dir():
            continue
        if not child.name.lower().startswith("faers_ascii_"):
            continue
        ad = _resolve_ascii_subdir(child)
        if ad is None:
            continue
        demos = sorted(ad.glob("DEMO*.txt"))
        if not demos:
            continue
        period = _period_from_filename(demos[0].name)
        if not period:
            continue
        out.append((ad, period))
    return out


def process_one_quarter(
    ascii_dir: Path,
    output_dir: Path,
    period: str,
    compression: str,
) -> int:
    """Egy negyedév feldolgozása. Vissza: 0 = OK, 1 = hiba."""
    out_quarter = output_dir.resolve() / period
    out_quarter.mkdir(parents=True, exist_ok=True)

    demo_source_name: str | None = None

    for prefix, table in FILE_PREFIXES:
        paths = sorted(ascii_dir.glob(f"{prefix}*.txt"))
        if not paths:
            print(f"Figyelmeztetés: nincs {prefix}*.txt - {table}.parquet kihagyva ({ascii_dir}).", file=sys.stderr)
            continue
        if len(paths) > 1:
            print(f"Figyelmeztetés: több {prefix}*.txt, az első: {paths[0].name}", file=sys.stderr)

        path = paths[0]
        df = _read_ascii_table(path)

        if table == "demo":
            demo_source_name = path.name
            df = df.copy()
            df["source_file"] = path.name
            df["ascii_period"] = period

        if table == "reac":
            df = _add_reaction_seq(df)

        out_path = out_quarter / f"{table}.parquet"
        df.to_parquet(out_path, engine="pyarrow", index=False, compression=compression)
        print(f"  [{period}] {table}: {len(df):,} sor -> {out_path.name}")

    if demo_source_name is None:
        print(f"Hiba: nincs DEMO*.txt: {ascii_dir}", file=sys.stderr)
        return 1

    print(f"Kész: {out_quarter}")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(
        description="FAERS ASCII ($) -> Parquet táblák (egy vagy több negyedév).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Legalább egy legyen: --ascii-dir (akár többször) VAGY --scan-root.
--year / --period csak --scan-root mellett értelmezett.
        """.strip(),
    )
    p.add_argument(
        "--ascii-dir",
        type=Path,
        action="append",
        dest="ascii_dirs",
        default=None,
        metavar="PATH",
        help="ASCII mappa (DEMO*.txt itt vagy szülő/faers_ascii_*/ASCII). Megismételhető.",
    )
    p.add_argument(
        "--scan-root",
        type=Path,
        default=None,
        help="Pl. datalibs: faers_ascii_* csomagok felfedezése.",
    )
    p.add_argument(
        "--year",
        type=int,
        default=None,
        metavar="YYYY",
        help="Csak ezen év negyedei (pl. 2026) - kizárólag --scan-root mellett.",
    )
    p.add_argument(
        "--period",
        type=str,
        default=None,
        metavar="YYYYQN",
        help="Egy negyedév (pl. 2020Q4) - kizárólag --scan-root mellett szűr.",
    )
    p.add_argument(
        "--output-dir",
        type=Path,
        required=True,
        help="Gyökér (pl. processed); alatta <YYYY>Q<N>/.",
    )
    p.add_argument(
        "--ascii-period",
        type=str,
        default=None,
        help="Csak ha pontosan egy --ascii-dir van: kényszerített negyedév (ritka).",
    )
    p.add_argument(
        "--compression",
        default="snappy",
        help="PyArrow parquet tömörítés (alap: snappy).",
    )
    args = p.parse_args()

    if not args.scan_root and not args.ascii_dirs:
        print("Adj meg --ascii-dir (egy vagy több) vagy --scan-root.", file=sys.stderr)
        return 1

    if args.year is not None and args.scan_root is None:
        print("--year csak --scan-root mellett használható.", file=sys.stderr)
        return 1

    if args.period is not None and args.scan_root is None:
        print("--period csak --scan-root mellett használható.", file=sys.stderr)
        return 1

    if args.ascii_period and args.ascii_dirs and len(args.ascii_dirs) != 1:
        print("--ascii-period csak egyetlen --ascii-dir esetén engedélyezett.", file=sys.stderr)
        return 1

    jobs: list[tuple[Path, str]] = []

    if args.scan_root:
        root = args.scan_root.resolve()
        discovered = discover_quarters(root)
        if args.period:
            want = args.period.strip().upper()
            discovered = [(ad, per) for ad, per in discovered if per == want]
        if args.year is not None:
            y = str(args.year)
            discovered = [(ad, per) for ad, per in discovered if per.startswith(y)]
        for ad, per in discovered:
            jobs.append((ad, per))
        print(f"--scan-root {root}: {len(jobs)} negyedév a szűrés után.")

    if args.ascii_dirs:
        for raw in args.ascii_dirs:
            ad = _resolve_ascii_subdir(raw.resolve())
            if ad is None:
                print(f"Nem található DEMO*.txt: {raw}", file=sys.stderr)
                return 1
            demos = sorted(ad.glob("DEMO*.txt"))
            if not demos:
                print(f"Nincs DEMO*.txt: {ad}", file=sys.stderr)
                return 1
            period = args.ascii_period or _period_from_filename(demos[0].name)
            if not period:
                print(f"Adj meg --ascii-period (nem sikerült a fájlnévből: {demos[0].name}).", file=sys.stderr)
                return 1
            jobs.append((ad, period))

    if not jobs:
        print("Nincs feldolgozandó negyedév (üres lista a szűrés után).", file=sys.stderr)
        return 1

    # Egy negyedév (period) egyszer - ugyanazon év két csomagja ritka; utolsó nyer
    by_period: dict[str, tuple[Path, str]] = {}
    for item in jobs:
        by_period[item[1]] = item
    jobs = sorted(by_period.values(), key=lambda x: x[1])

    out_root = args.output_dir.resolve()
    rc = 0
    for ad, period in jobs:
        print(f"--- Feldolgozás: {period} ({ad}) ---")
        if process_one_quarter(ad, out_root, period, args.compression) != 0:
            rc = 1

    return rc


if __name__ == "__main__":
    raise SystemExit(main())
