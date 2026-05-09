# 1. Teljes adatfeldolgozási módszertan: nyers FAERS -> Parquet -> DuckDB -> tisztított nézetek

Ez a dokumentum részletesen leírja a projekt adat-előkészítési láncát a nyers FDA FAERS állományoktól a lekérdezésre kész tisztított nézetekig. A cél egy reprodukálható, auditálható és későbbi statisztikai, valamint prediktív elemzésre stabilan használható adatréteg előállítása.

---

## Cél és hatókör

- A bemeneti, negyedéves FAERS ASCII fájlok egységes szerkezetbe konvertálása.
- Több időszak összefűzése egy központi DuckDB adatbázisba.
- Esetszintű deduplikálás és elemzési időablakra szűrés.
- Referenciatáblák csatolása (fókusz gyógyszerek, címkék).
- Olyan nézetek létrehozása, amelyek közvetlenül használhatók a `FAERS_EDA_QUERY.sql` és `ml_case_features.sql` ágakban.

---

## Folyamat áttekintése

```
FDA FAERS ASCII (.txt, $ delimiter)
        |
        v
analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py
        |
        v
processed/<YYYY>Q<N>/*.parquet
  (demo, drug, reac, outc, indi, ther, rpsr)
        |
        v
analysis/01_Database_Building/scripts/build_faers_duckdb.py
        |
        v
processed/faers.duckdb
  (demo, drug, reac, outc, indi, ther, rpsr)
        |
        v
analysis/01_Database_Building/scripts/apply_faers_clean_views.py
  + analysis/01_Database_Building/scripts/sql/faers_clean_views.sql
        |
        v
demo_clean, drug_clean, reac_clean, outc_clean, indi_clean, ther_clean, rpsr_clean
```

---

## Használt könyvtárak és technológiák

### Python szint

| Könyvtár | Hol használjuk | Miért használjuk |
|----------|----------------|------------------|
| `pandas` | `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py` | Nagyméretű, táblás adat beolvasása, szöveges mezők kontrollált kezelése, Parquet írás |
| `pyarrow` | `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py` (`engine="pyarrow"`) | Stabil, oszlop-orientált Parquet backend tömörítéssel |
| `duckdb` | `analysis/01_Database_Building/scripts/build_faers_duckdb.py`, `analysis/01_Database_Building/scripts/apply_faers_clean_views.py` | Gyors, lokális analitikus SQL-motor egyetlen `.duckdb` fájlban |
| `argparse` | minden futtatható scriptben | Egységes CLI-paraméterezés, reprodukálható futtatás |
| `pathlib` | minden scriptben | Platformfüggetlen útvonal- és fájlkezelés |
| `subprocess` | `analysis/01_Database_Building/scripts/build_faers_duckdb.py` | Pipeline-lépések láncolása (tisztítás automatikus triggerelése) |

### SQL szint

| Elem | Szerep |
|------|--------|
| `analysis/01_Database_Building/scripts/sql/faers_clean_views.sql` | Tisztítási és standardizáló nézetek |
| DuckDB SQL makrók és CTE-k | Ismétlődő logika tiszta szervezése és transzparens lekérdezési lánc |

---

## Környezet és reprodukálhatóság (szakdolgozati módszertani leíráshoz)

- A projekt függőségei a `requirements.txt` fájlban verzióminimumokkal vannak rögzítve (`>=`).
- A pipeline adatépítési magja szempontjából a kritikus csomagok:
  - `pandas>=2.0.0`
  - `pyarrow>=14.0.0`
  - `duckdb>=0.10.0`
- Reprodukálható futtatáshoz javasolt:
  1. külön virtuális környezet létrehozása,
  2. `pip install -r requirements.txt`,
  3. ugyanazon bemeneti FAERS negyedévek és referencia CSV-k használata.

---

## Részletes módszertan, lépésenként

## 1) ASCII -> Parquet konverzió

**Fájl:** `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py`

### Bemenet

- FAERS negyedéves export mappák.
- Tipikus fájlok: `DEMO`, `DRUG`, `REAC`, `OUTC`, `INDI`, `THER`, `RPSR`.
- Elválasztó: `$`.

### Feldolgozási logika

1. A script a megadott célidőszak(oka)t azonosítja (`--scan-root`, `--period`, `--year`).
2. Minden szükséges FAERS doménfájlt betölt.
3. Oszlopneveket és típusokat következetes formára igazít.
4. A kimenetet doménenként külön Parquet fájlokba menti.
5. A fájlszerkezet negyedévenként marad szétválasztva, hogy későbbi részfuttatások olcsók legyenek.

### Kimenet

- `processed/<YYYY>Q<N>/demo.parquet`
- `processed/<YYYY>Q<N>/drug.parquet`
- `processed/<YYYY>Q<N>/reac.parquet`
- `processed/<YYYY>Q<N>/outc.parquet`
- `processed/<YYYY>Q<N>/indi.parquet`
- `processed/<YYYY>Q<N>/ther.parquet`
- `processed/<YYYY>Q<N>/rpsr.parquet`

### Minőségellenőrzés

- Ellenőrzendő, hogy minden doménfájl létrejött-e.
- Ellenőrzendő, hogy az oszlopkészlet negyedévek között kompatibilis.
- Hibás bemenetnél a script explicit hibaüzenettel álljon meg, ne csendben folytasson.

---

## 2) Parquet -> DuckDB nyers táblák

**Fájl:** `analysis/01_Database_Building/scripts/build_faers_duckdb.py`

### Bemenet

- A `processed/` alatt lévő negyedéves Parquet mappák.

### Feldolgozási logika

1. A script végigiterál a kiválasztott időszakokon.
2. Doménenként összevonja a negyedéves Parquet adatokat (`UNION ALL`).
3. Felépíti a közös nyers táblákat: `demo`, `drug`, `reac`, `outc`, `indi`, `ther`, `rpsr`.
4. Az adatbázisfájl létrejön: `processed/faers.duckdb`.
5. A script automatikusan meghívja a tisztítási lépést (`apply_faers_clean_views.py`), így a pipeline egyben futtatható.

### Tervezési döntés

- Ebben a lépésben nincs tudományos szűrés, csak strukturális egyesítés.
- Azért fontos, mert minden későbbi elemzés ugyanarra a nyers bázisra épül.

### Minőségellenőrzés

- Sor- és táblaellenőrzés (`COUNT(*)`) doménenként.
- Negyedéves inputok és összevont output rekordszámainak konzisztenciája.

---

## 3) Referenciatáblák és tisztított nézetek

**Fájlok:** `analysis/01_Database_Building/scripts/apply_faers_clean_views.py`, `analysis/01_Database_Building/scripts/sql/faers_clean_views.sql`

### Bemenet

- `processed/faers.duckdb`
- `analysis/01_Database_Building/scripts/data/ref_covid_focus_drugs.csv`
- `analysis/01_Database_Building/scripts/data/ref_value_labels_hu.csv`
- `analysis/01_Database_Building/scripts/data/ref_column_labels_hu.csv`

### Feldolgozási logika

1. CSV referenciafájlok betöltése DuckDB táblákba:
   - `ref_covid_focus_drugs`
   - `ref_value_labels_hu`
   - `ref_column_labels_hu`
2. SQL makrók és tisztítási nézetek létrehozása.
3. Esetszintű deduplikálás:
   - `caseid` szerint egy rekord marad.
   - prioritás: legnagyobb `caseversion`, döntetlennél `primaryid`.
4. Dátumérvényesítés:
   - csak értelmezhető `fda_dt` marad.
5. Elemzési időablak:
   - `2019-09-11` -> `2021-03-10`.
6. Fáziscímkézés:
   - `covid_phase` az `fda_dt` alapján.
7. Gyermek nézetek szűrése:
   - csak a tisztított esethalmazhoz kapcsolódó rekordok maradnak.
   - `drug_clean` esetén további feltétel: `role_cod = 'PS'`.

### Kimenet

- `demo_clean`
- `drug_clean`
- `reac_clean`
- `outc_clean`
- `indi_clean`
- `ther_clean`
- `rpsr_clean`

### Miért ez a lépés a pipeline kritikus pontja?

- Itt történik a módszertanilag legfontosabb minta-definíció.
- Minden statisztikai összehasonlítás és modell ezt a réteget használja.
- A különböző elemzési ágak közötti eredmény-összevethetőséget ez biztosítja.

---

## Reprodukálhatósági ajánlott futtatási sorrend

1. `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py` (kiválasztott negyedévek).
2. `analysis/01_Database_Building/scripts/build_faers_duckdb.py` (egyesítés + tisztítás triggerelése).
3. Szükség esetén külön `analysis/01_Database_Building/scripts/apply_faers_clean_views.py` újrafuttatás referenciafájl-változás után.
4. Ellenőrző lekérdezések: DuckDB SQL (`SELECT COUNT(*) ...`) a létrejött táblákra és nézetekre.

---

## Kockázatok és kontrollpontok

- **Schema drift a FAERS exportokban:** negyedévek között oszlopeltérés lehet; futtatás előtt oszlopellenőrzés javasolt.
- **Dátumparse hibák:** a `fda_dt` minőség közvetlenül befolyásolja a fázisbesorolást.
- **Referenciatábla verziózás:** a fókusz gyógyszerlista módosítása eredményváltozást okozhat; verziókövetés szükséges.
- **Nyers vs. tisztított rekordszám eltérés:** ez várható, de dokumentálni kell a változás mértékét.

---

## Rövid összegzés

- A pipeline három fő technikai lépcsőből áll: konverzió, egyesítés, tisztítás.
- A tisztított nézetek jelentik a közös elemzési adatalapot.
- A strukturális (`02_STRUCTURAL_ANALYSIS.md`) és prediktív (`03_PREDICTIVE_MODEL.md`) ág pontosan erre a rétegre épül.
