# FAERS adat – FDA ASCII csomag (projekt)

A szakdolgozat adatfeldolgozása a **FDA közzétett FAERS negyedéves ASCII** fájlokon alapul (`$` elválasztó). Ez **nem** azonos az openFDA JSON/E2B mezőnevekkel; a kulcs a **`primaryid`** (és ahol szükséges: `caseid`).

---

## Adatgyűjtés és feldolgozás

1. Töltsd le a kívánt negyedév **ASCII** csomagját az FDA oldaláról, és csomagold ki (pl. `datalibs/faers_ascii_2020Q4/ASCII/`).

2. **Parquet** (nyers szöveg oszlopok, nincs típuskonverzió tároláskor).

Egy negyedév (a negyedév a `DEMO*.txt` fájlnévből derül ki, vagy `--ascii-period`):

```bash
python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py ^
  --ascii-dir datalibs/faers_ascii_2020Q4/ASCII ^
  --output-dir processed
```

Több mappa egyszerre (`--ascii-dir` megismételhető):

```bash
python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py ^
  --ascii-dir datalibs/faers_ascii_2020Q4/ASCII ^
  --ascii-dir datalibs/faers_ascii_2021Q1/ASCII ^
  --output-dir processed
```

Összes `datalibs/faers_ascii_*` csomag feldolgozása:

```bash
python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --output-dir processed
```

Csak egy év (pl. 2026 összes negyede):

```bash
python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --year 2026 --output-dir processed
```

Csak egy konkrét negyedév a felfedezett csomagok közül:

```bash
python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py --scan-root datalibs --period 2025Q3 --output-dir processed
```

Kimenet: `processed/<YYYY>Q<N>/` — `demo.parquet`, `drug.parquet`, `reac.parquet`, `outc.parquet`, `indi.parquet`, `ther.parquet`, `rpsr.parquet`.

3. **DuckDB** (összes negyedéves Parquet egy fájlban):

```bash
python analysis/01_Database_Building/scripts/build_faers_duckdb.py --processed processed --quarters 2020Q4
```

Alapértelmezett kimenet: `processed/faers.duckdb`. Több negyedév: `--quarters 2020Q4 2021Q1 ...`

4. **SQL** (read-only):

```bash
duckdb processed/faers.duckdb "SELECT COUNT(*) FROM demo"
```

**DuckDB** közvetlenül is használható Jupyterből: `duckdb.connect("processed/faers.duckdb", read_only=True)`.

---

## Fájl → tábla megfeleltetés

| ASCII fájl minta | Parquet / DuckDB tábla |
|------------------|-------------------------|
| `DEMO*.txt` | `demo` |
| `DRUG*.txt` | `drug` |
| `REAC*.txt` | `reac` |
| `OUTC*.txt` | `outc` |
| `INDI*.txt` | `indi` |
| `THER*.txt` | `ther` |
| `RPSR*.txt` | `rpsr` |

---

## Oszlopok és jelentésük

A fejléc a döntő: egy-egy negyedévben előfordulhat plusz vagy más nevű oszlop. Az alábbiak a **tipikus FDA FAERS ASCII** mezők rövid magyarázata; a pontos kódjegyzékhez lásd a „Kódtáblák és dokumentáció” szakaszt és az FDA leírást.

### `demo` (`DEMO*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Egyedi eset-azonosító (publikus „Primary ID”). A táblák közös kulcsa. |
| `caseid` | Rövid esetazonosító / belső case ID. |
| `caseversion` | Az eset verziószáma (ugyanahoz az esethez több verzió is lehet). |
| `i_f_code` | Initial vs. Follow-up: első bejelentés vagy utólagos frissítés (pl. I / F). |
| `event_dt` | Esemény / mellékhatás dátuma (tipikusan `CCYYMMDD`, ritkén rövidebb formátum). |
| `mfr_dt` | Dátum, amikor a gyártó megkapta vagy rögzítette a jelentést. |
| `init_fda_dt` | Az FDA első fogadási dátuma (initial receipt). |
| `fda_dt` | Az FDA utolsó fogadási dátuma (aktuális verzió). |
| `rept_cod` | Jelentés típusának kódja (pl. expedited / periodic – ASCII kódok, lásd FDA). |
| `auth_num` | Engedélyezési / hivatkozási szám, ha van. |
| `mfr_num` | Gyártó által adott jelentésazonosító. |
| `mfr_sndr` | Gyártó / küldő neve vagy kódja. |
| `lit_ref` | Irodalmi hivatkozás, ha a jelentés irodalomból származik. |
| `age` | Életkor értéke (szám). |
| `age_cod` | Életkor egysége (pl. év, hónap – kód). |
| `age_grp` | Életkor csoport (FDA kódsorozat, pl. gyermek / felnőtt). |
| `sex` | Nyers: M / F / UNK stb.; a **`demo_clean`** nézetben **NULL / üres** → **N/A**, egyébként **TRIM** (eredeti kód megmarad). |
| `e_sub` | Expedited bejelentés jelzője (ha szerepel). |
| `wt` | Testsúly értéke. |
| `wt_cod` | Testsúly egysége (pl. KG). |
| `rept_dt` | Bejelentés / jelentés dátuma. |
| `to_mfr` | Dátum / mező a gyártó felé irányuló továbbításhoz (ha kitöltött). |
| `occp_cod` | Bejelentő foglalkozás kódja (orvos, gyógyszerész, fogyasztó, stb.). |
| `reporter_country` | Bejelentő országkódja; a **`demo_clean`** nézetben **NULL / üres** → **N/A**, egyébként **TRIM** (eredeti érték). |
| `occr_country` | Az esemény helye szerinti ország (előfordulás). |
| `source_file` | *(feldolgozó)* A beolvasott DEMO fájl neve, pl. `DEMO20Q4.txt`. |
| `ascii_period` | *(feldolgozó)* Negyedév címke, pl. `2020Q4`. |

### `drug` (`DRUG*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Kapcsolódó eset (`demo.primaryid`). |
| `caseid` | Kapcsolódó eset (`demo.caseid`). |
| `drug_seq` | Gyógyszer sorszáma az adott eseten belül (1, 2, …). |
| `role_cod` | Szerep: pl. PS = primary suspect, C = concomitant, I = interacting (FDA kódok). |
| `drugname` | Kereskedelmi / megjelölt készítménynév. |
| `prod_ai` | Hatóanyag / összetevő szövege. |
| `val_vbm` | Validáció / piaci jellegű megjegyzés (FDA mező; részletek a hivatalos kódtárban). |
| `route` | Adagolási út (pl. Oral, Unknown). |
| `dose_vbm` | Adag szabad szöveges leírása. |
| `cum_dose_chr` | Kumulatív adag (szöveg). |
| `cum_dose_unit` | Kumulatív adag egysége. |
| `dechal` | Dechallenge (a gyógyszer elhagyása után a reakció változása) – jelölés. |
| `rechal` | Rechallenge – jelölés. |
| `lot_num` | Gyártási tét / lot szám. |
| `exp_dt` | Lejárat dátuma, ha megadva. |
| `nda_num` | NDA / alkalmazás szám (USA). |
| `dose_amt` | Adag mennyisége. |
| `dose_unit` | Adag egysége (pl. MG). |
| `dose_form` | Gyógyszerforma (pl. tabletta). |
| `dose_freq` | Adagolási gyakoriság szövege. |

### `reac` (`REAC*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `reaction_seq` | *(feldolgozó)* Soron belüli sorszám ugyanazon `primaryid` + `caseid` pároshoz (a nyers fájlban nincs külön seq). |
| `primaryid` | Kapcsolódó eset. |
| `caseid` | Kapcsolódó eset. |
| `pt` | MedDRA Preferred Term – a mellékhatás / esemény kifejezése. |
| `drug_rec_act` | Gyógyszer–reakció megjegyzés / kapcsolódó akció szövege (ha kitöltött). |

A **`reac`** / **`reac_clean`** a **reakciót (PT)** tartalmazza. Az esemény **kimenete (outcome)** külön: **`OUTC`** tábla, **`outc_cod`** — lásd **`outc_clean`**.

### `outc` (`OUTC*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Kapcsolódó eset. |
| `caseid` | Kapcsolódó eset. |
| `outc_cod` | Esemény kimenetelének kódja (pl. recovered, fatal – FDA OUTC kódok). |

### `indi` (`INDI*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Kapcsolódó eset. |
| `caseid` | Kapcsolódó eset. |
| `indi_drug_seq` | Melyik gyógyszer-sorhoz tartozik az indikáció (`drug.drug_seq` szerint). |
| `indi_pt` | Indikáció szövege (MedDRA PT vagy szabad szöveg). |

### `ther` (`THER*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Kapcsolódó eset. |
| `caseid` | Kapcsolódó eset. |
| `dsg_drug_seq` | Melyik gyógyszerhez tartoznak a terápiás időablak adatok (`drug.drug_seq`). |
| `start_dt` | Terápia / adagolás kezdő dátuma (`CCYYMMDD` jelleg). |
| `end_dt` | Befejező dátum. |
| `dur` | Időtartam értéke. |
| `dur_cod` | Időtartam egysége / kódja. |

### `rpsr` (`RPSR*.txt`)

| Oszlop | Jelentés |
|--------|----------|
| `primaryid` | Kapcsolódó eset. |
| `caseid` | Kapcsolódó eset. |
| `rpsr_cod` | Jelentés forrásának kódja (pl. tanulmány, spontán – FDA kódok). |

---

## Sorstruktúra

- **demo:** 1 sor = 1 eset (jelentés) a publikus ASCII nézetben.
- **drug:** 1 sor = 1 gyógyszer-sor a jelentéshez; `drug_seq` sorszám.
- **reac:** 1 sor = 1 reakció (PT); `reaction_seq` a feldolgozó által hozzáadott azonosító.
- **outc / indi / ther / rpsr:** 1 sor = egy megfelelő részrekord.

**Kapcsolat:** `primaryid` (és szükség szerint `caseid`) köti össze a táblákat.

---

## Kódtáblák és dokumentáció

A pontos értelmezéshez használd az FDA FAERS / ICH dokumentációját és a csomaghoz mellékelt leírást. Indítópontok:

- [FDA FAERS – Quarterly Data Files](https://www.fda.gov/drugs/questions-and-answers-fdas-adverse-event-reporting-system-faers/fda-adverse-event-reporting-system-faers-public-dashboard)
- A negyedéves ASCII csomagban szereplő **README / file structure** (ha van) — a projektben a minta mappa csak a `.txt` fájlokat tartalmazta, külön specifikációs PDF nélkül.

Tipikus kódmezők (röviden):

- `rept_cod` — jelentés típusa (ASCII kódok, pl. spontán vs. egyéb; nem ugyanaz, mint az openFDA numerikus `reporttype`).
- `role_cod` — gyógyszer szerepe (pl. suspect / concomitant; FDA PS/C/I jellegű kódok).
- `outc_cod` — kimenet (pl. recovered, fatal – FDA OUTC kódok).
- `i_f_code` — initial vs. follow-up jelleg.
- `rpsr_cod` — jelentés forrása.

---

## Tisztított nézetek (`analysis/01_Database_Building/scripts/sql/faers_clean_views.sql`)

- **`faers_other`:** **NULL / teljesen üres** sztring → **`N/A`**; egyéb nem üres → **`TRIM`** (eredeti érték, pl. **Other** változatlanul).
- **`faers_sex` / `faers_reporter_country`:** ugyanaz a szabály mint **`faers_other`** (alias a nézetekben).
- **`demo_clean`:** ugyanahhoz a **`caseid`**-hez csak a **legnagyobb `caseversion`** sor marad (a teljes `demo`-n számítva); ezután csak azok, ahol **`fda_dt`** parse-olható **és** **2019-09-11 – 2021-03-10** közé esik. **`demo_clean.covid_phase`:** *Pandémia előtti időszak*, *Első félév (WHO járványnak nyilvánítás)*, *Második félév* (lásd a dátumhatárok a SQL-ben).
- **`drug_clean` / `reac_clean` / `outc_clean`:** csak olyan **`primaryid`**, amely **`demo_clean`**-ben van — tehát a megmaradt legújabb verzió **`primaryid`**-je (a régi verziók gyereksorai kiesnek).
- **`reac_clean`:** **`primaryid`**, **`caseid`**, **`reaction_seq`**, **`pt`**, **`drug_rec_act`**. **Kimenet (outcome)** csak **`outc_clean`** (`outc_cod`), nem a `reac` táblában.

Magyar címkék (megjelenítéshez): `analysis/01_Database_Building/scripts/data/ref_value_labels_hu.csv` (**`N/A`** → „Nincs adat” a fordításokban).

---

## Notebookok

- `notebooks/FAERS_EDA.ipynb` — exploratív elemzés: **táblázatos kimutatások** (teljes N, kitöltöttség, **COVID-fázis**), top 10 hatóanyag / mellékhatás; **kimenet (outcome)** az **`outc_clean`** rétegen (`outc_cod` ⋈ `demo`). DuckDB `GROUP BY` / pivot. Alkalmazás: `python analysis/01_Database_Building/scripts/apply_faers_clean_views.py`.

---

## Függőségek

Lásd `requirements.txt` (pandas, pyarrow, duckdb).
