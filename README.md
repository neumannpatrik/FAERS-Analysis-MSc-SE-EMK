# Szakdolgozat - FAERS pipeline

Rovid, reprodukalhato folyamat FAERS adatok feldolgozasara es modellezesre.

## Projektcel

- Nyers FAERS ASCII -> strukturalt adatbazis (`processed/faers.duckdb`)
- Tisztitott nezetek letrehozasa (`*_clean`)
- Strukturális (drift/EDA) es prediktiv modellezesi SQL + notebook futtatas

## Mappastruktura (lenyeges)

- `analysis/01_Database_Building/scripts/` - pipeline Python scriptek
- `analysis/01_Database_Building/scripts/sql/` - SQL folyamatfajlok
  - `faers_clean_views.sql`
  - `FAERS_EDA_QUERY.sql`
  - `ml_case_features.sql`
- `analysis/01_Database_Building/scripts/data/` - referencia CSV-k
- `analysis/01_Database_Building/` - adatbazis-epitesi jegyzetek helye
- `analysis/02_Model_Drift/Model_Drift_Analysis.ipynb` - strukturális/drift notebook
- `analysis/03_Predictive_Model/Predictive_Model.ipynb` - prediktiv notebook
- `analysis/Exports/` - futas kozben keletkezo exportok
  - `Data Drift/`
  - `Predictive Model and Model Drift/`
- `docs/` - modszerleiras

## Futtatasi sorrend

1. `python analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py ...`
2. `python analysis/01_Database_Building/scripts/build_faers_duckdb.py`
3. (ha kell) `python analysis/01_Database_Building/scripts/apply_faers_clean_views.py`
4. `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql` futtatas (strukturális ag)
5. `analysis/01_Database_Building/scripts/sql/ml_case_features.sql` futtatas (prediktiv feature tabla)
6. `analysis/02_Model_Drift/Model_Drift_Analysis.ipynb`
7. `analysis/03_Predictive_Model/Predictive_Model.ipynb`

## Fuggosegek

Telepites:

`pip install -r requirements.txt`

## Git megjegyzes

A `.gitignore` ugy van beallitva, hogy a generalt artefaktok (pl. `processed/`, exportok, `.duckdb`, kepek, xlsx, joblib) ne keruljenek fel, de a futtathato pipeline forrasai igen.
