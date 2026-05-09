# 4. End-to-end módszertani leírás (lépésről lépésre)

Ez a dokumentum a teljes szakdolgozati adat- es modellezési folyamat részletes, gyakorlati leírása. A cél, hogy egyetlen helyen legyen meg:

- mit csinálunk,
- miért csináljuk,
- hogyan futtatjuk,
- milyen könyvtárakkal és módszertannal,
- milyen ellenőrzési pontokkal.

---

## 1) Cél és módszertani keret

### Kutatási cél

- A FAERS adatokon a halálos kimenetel (`DE`) prediktív modellezése.
- A pre-COVID időszakon tanított modell külső értékelése COVID időszakokra (drift szemlélet).
- Strukturális (leíró) és prediktív (modellező) ág közös adatalapról.

### Miért közös adatalap?

- Összehasonlíthatóság: minden ág ugyanarra a tisztított mintára épül.
- Reprodukálhatóság: ugyanaz a deduplikáció, dátumszűrés és időablak.
- Auditálhatóság: eltérés esetén visszakövethető, hogy hol keletkezik.

---

## 2) Folyamat áttekintés

```text
Nyers FAERS ASCII fájlok
        |
        v
analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py
        |
        v
processed/<YYYY>Q<N>/*.parquet
        |
        v
analysis/01_Database_Building/scripts/build_faers_duckdb.py
        |
        v
processed/faers.duckdb (nyers táblák)
        |
        v
analysis/01_Database_Building/scripts/apply_faers_clean_views.py
  + analysis/01_Database_Building/scripts/sql/faers_clean_views.sql
        |
        v
*_clean nézetek + referencia táblák
        |
        +--> analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql (strukturális ág)
        |         |
        |         v
        |   summary_* táblák + dolgozati export
        |
        +--> analysis/01_Database_Building/scripts/sql/ml_case_features.sql (prediktív ág)
                  |
                  v
            ml_case_features
                  |
                  v
        analysis/03_Predictive_Model/Predictive_Model.ipynb (jelenlegi modellezési folyamat)
                  |
                  +--> baseline + tuning + final test + drift + SHAP
```

---

## 3) Könyvtárak és technológiák (miért ezeket használjuk)

### Python alapréteg

- `duckdb`: lokális, gyors OLAP jellegű SQL futtatás egyetlen fájlban.
- `pandas`: táblás transzformációk, exportok, riportok.
- `pyarrow`: Parquet backend és tömörített oszlopfájl-formátum támogatás.
- `numpy`: numerikus műveletek és metrika-előkészítés.
- `pathlib`: platformfüggetlen útvonalkezelés.
- `argparse`: reprodukálható CLI futtatások.
- `subprocess`: pipeline lépések láncolása scriptből.
- `joblib`: modellek és keresési objektumok mentése/visszatöltése.
- `openpyxl`: többlapos Excel export (`pd.ExcelWriter`).

### SQL réteg

- DuckDB SQL: aggregációk, időszakos bontások, temp táblák.
- CTE-k: köztes logika tiszta szakaszolása.
- Makrók (`faers_other`, `faers_join_key`, stb.): ismétlődő tisztítási logika centralizálása.

### Modellezési és statisztikai réteg

- `scikit-learn`: split, pipeline, preprocessing, baseline modellek, metrikák.
- `xgboost` (`XGBClassifier`): erős boosting baseline összehasonlításhoz.
- `scipy.stats`: korrelációs/statisztikai vizsgálatok.
- `matplotlib`: EDA + metrika + konfúziós és görbeábrák.
- `shap`: modellmagyarázhatóság (globális/lokális hatások).

---

### Verzióminimumok (requirements.txt alapján)

- Adatépítés: `pandas>=2.0.0`, `pyarrow>=14.0.0`, `duckdb>=0.10.0`
- Modellezés: `scikit-learn>=1.2.0`, `xgboost>=2.0.0`, `shap>=0.43.0`, `scipy>=1.10.0`, `matplotlib>=3.6.0`
- Export: `openpyxl` (Excel mentéshez)

Megjegyzés:

- `lightgbm`, `optuna`, `lxml`, `requests` szerepelnek a projekt függőségek között, de ebben a dokumentált fő pipeline-ban jelenleg nem kulcselemek.

---

## 4) Részletes lépések: adatpipeline

## 4.1) ASCII -> Parquet konverzió

**Fájl:** `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py`

### Mit csinálunk?

- A negyedéves FAERS ASCII (`$` delimiter) állományokat doménenként Parquet-re alakítjuk.
- Domének: `demo`, `drug`, `reac`, `outc`, `indi`, `ther`, `rpsr`.

### Miért?

- A Parquet oszloporientált, gyorsabban olvasható és tömör.
- Egyszerűbbé teszi a negyedéves részfuttatásokat és újrafeldolgozást.

### Hogyan?

1. Célidőszakok azonosítása.
2. Fájlok beolvasása egységes oszlopnév/típus-kezeléssel.
3. Doménenként mentés `processed/<YYYY>Q<N>/` alá.

### Ellenőrzés

- Minden doménfájl létrejött-e.
- Opcionálisan oszlopszintű kompatibilitás ellenőrzése negyedévek között.

---

## 4.2) Parquet -> központi DuckDB

**Fájl:** `analysis/01_Database_Building/scripts/build_faers_duckdb.py`

### Mit csinálunk?

- Negyedévenkénti Parquet-ek összevonása nyers DuckDB táblákba.

### Miért?

- Egységes, SQL-ből közvetlenül kezelhető adatalap kell a további ágaknak.

### Hogyan?

1. Parquet inputok iterálása időszakonként.
2. Doménenként `UNION ALL`.
3. Nyers táblák létrehozása a `processed/faers.duckdb` fájlban.
4. Tisztítási lépés triggerelése (`apply_faers_clean_views.py`).

### Ellenőrzés

- Sor- és rekordszám-konzisztencia doménenként.

---

## 4.3) Tisztított nézetek + referencia réteg

**Fájlok:** `analysis/01_Database_Building/scripts/apply_faers_clean_views.py`, `analysis/01_Database_Building/scripts/sql/faers_clean_views.sql`

### Mit csinálunk?

- Betöltjük a referencia CSV-ket (fókusz lista, címkék).
- Létrehozzuk a tisztított nézeteket.

### Miért?

- A tudományos összehasonlítás csak konzisztens mintán értelmezhető.
- Azonos deduplikáció és dátumlogika kell minden későbbi elemzéshez.

### Hogyan?

1. Makrók a standardizáláshoz (`faers_other`, `faers_join_key`, `faers_sex`).
2. `demo_clean`:
   - `caseid` alapú deduplikáció (`ROW_NUMBER` + `caseversion` prioritás),
   - `fda_dt` parse,
   - időablak szűrés (`2019-09-11` - `2021-03-10`),
   - `covid_phase` képzés.
3. Gyermeknézetek (`drug_clean`, `reac_clean`, ...):
   - csak a `demo_clean`-hez illeszkedő rekordok,
   - `drug_clean` esetén `role_cod = 'PS'`.

### Kimenet

- `demo_clean`, `drug_clean`, `reac_clean`, `outc_clean`, `indi_clean`, `ther_clean`, `rpsr_clean`

---

## 5) Strukturális elemzési ág (nem predikció)

**Fájl:** `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql`

### Mit csinálunk?

- Időszakos és ATC-alapú szerkezeti összehasonlításokat készítünk.
- Fókusz gyógyszeres eseteket képezünk (`is_focus_drug`, `is_focus_case`).

### Miért?

- Cél a jelentési mintázat változásának leírása, nem osztályozás.
- Megmutatja, hogyan módosul a fókusz gyógyszerek aránya és ATC szerkezete.

### Hogyan?

1. `tmp_drug_base`:
   - `drug_clean` + `demo_clean` + `dim_focus_drug_atc`,
   - fókusz jelölés: `LOWER(d.prod_ai) = m.prod_ai_key`,
   - `is_focus_drug = 1/0`.
2. `tmp_case_flags`:
   - eset szintre aggregálás (`MAX(is_focus_drug)` -> `is_focus_case`).
3. Időbeli aggregációk:
   - napi/havi/periódus bontások,
   - fókusz arányok.
4. ATC összesítések:
   - fókusz esetek ATC-L1..L4 bontása,
   - summary táblák létrehozása.

### Kimenet

- `summary_*` jellegű táblák és exportálható aggregátumok.

---

## 6) Prediktív elemzési ág (részletes módszertan)

**Források:** `analysis/01_Database_Building/scripts/sql/ml_case_features.sql`, `analysis/03_Predictive_Model/Predictive_Model.ipynb`

## 6.1) Feature tábla létrehozása SQL-ben

### Mit csinálunk?

- Esetszintű (`primaryid`) feature mátrixot készítünk.

### Miért?

- A modellezéshez szükséges, hogy egy eset egy sor legyen.
- A célváltozó (`outcome_death`) explicit és reprodukálható legyen.

### Hogyan?

- Több `*_clean` forrásból aggregálunk:
  - demográfia, időzítés,
  - gyógyszeres számosságok/indikátorok,
  - reakció/outcome/indikáció számlálók,
  - jelentésforrás jellemzők.

## 6.2) Adatminőség és tisztítás a notebookban

### Mit csinálunk?

- Alap adatminőségi ellenőrzés.
- Szöveges hiányjelölések (`UNK`, `N/A`, üres stb.) egységesítése.
- Tisztítás előtti/utáni ellenőrző táblák és exportok.

### Miért?

- A heterogén hiánykódok torzíthatják a kategorikus kódolást.
- A pipeline csak konzisztens inputtal lesz stabil.

## 6.3) Időalapú felosztás és drift setup

### Mit csinálunk?

- Pre-COVID adatokból stratifikált `train/validation/test`.
- COVID 1. és 2. félév külön külső drift evaluation halmaz.

### Miért?

- A kutatási kérdés időbeli generalizációról szól.
- A drift mérést függetleníteni kell a tanítási/tuning folyamatoktól.

### Hogyan?

- `train_test_split` stratifikációval:
  - első lépés: pre-COVID test leválasztás,
  - második lépés: train/validation bontás.
- Split összefoglaló export (rekordszám + célarány).

## 6.4) Leakage kontroll és preprocessing elv

### Mit csinálunk?

- Kizárjuk az adatszivárgás-kockázatos oszlopokat.
- A preprocessing kizárólag trainen illeszkedik.

### Miért?

- A validációs és teszt metrikák csak így értelmezhetők.

### Hogyan?

- `Pipeline` + `ColumnTransformer`:
  - numerikus ág: `SimpleImputer(strategy="median")`,
  - kategorikus ág: `SimpleImputer(strategy="most_frequent")` + `OneHotEncoder`,
  - LR esetén `StandardScaler` is,
  - faalapú modelleknél skálázás nélkül.

## 6.5) Baseline modellek összehasonlítása

### Mit csinálunk?

- Egységes kiértékelő függvénnyel baseline modellek validációs mérése.
- Modellek: Logistic Regression, Random Forest, XGBoost.

### Miért?

- A végső modellválasztás több metrikán alapul, nem egyetlen számon.
- A célváltozó osztályaránya miatt a PR-AUC kiemelt fontosságú.

### Metrikák

- `accuracy`, `balanced_accuracy`, `precision`, `recall`, `f1`,
- `roc_auc`, `pr_auc`,
- `confusion_matrix` elemek (`tn`, `fp`, `fn`, `tp`).

### Kimenet

- Validációs táblák (Excel/CSV),
- ROC és PR görbe pontok,
- konfúziós mátrix ábrák.

## 6.6) Hiperparaméter-optimalizálás

### Mit csinálunk?

- A kiválasztott baseline (RF) célzott tuningja `RandomizedSearchCV`-vel.

### Miért?

- Jobb trade-off precision/recall és PR-AUC szempontból.
- Kontrollált keresési térrel javítható az általánosíthatóság.

### Hogyan?

- `StratifiedKFold` keresztvalidáció.
- Fő optimalizációs cél: PR-AUC.
- Mentés: a teljes keresési objektum (`joblib`), benne a `best_estimator_`.

## 6.7) Végső modell és független teszt

### Mit csinálunk?

- A validáció alapján kiválasztott optimalizált RF végső modellként fut.
- Független pre-COVID teszthalmazon történik a teljesítménybecslés.

### Miért?

- A tesztadat tuning közben nem használt, így torzítatlanabb a becslés.

### Kimenet

- final teszt metrikák,
- teszt konfúziós mátrix,
- teszt ROC és PR görbék,
- strukturált Excel exportok.

## 6.8) Drift értékelés COVID időszakokra

### Mit csinálunk?

- A pre-COVID-on fejlesztett final modell futtatása külső COVID eval halmazokon.

### Miért?

- Ez méri az időbeli generalizációt és potenciális teljesítményromlást.

### Hogyan?

- Azonos metrikakészlet minden időszakra.
- Validation vs Test vs Drift összehasonlító ábrák/exportok.

## 6.9) SHAP magyarázhatóság

### Mit csinálunk?

- Globális és lokális feature-hatás elemzés a faalapú végső modellen.

### Miért?

- A predikciók értelmezhetősége kutatási és szakmai szempontból kritikus.

### Hogyan?

- `shap.TreeExplainer`,
- mintavételes értelmezés és időszakok közötti összevetés.

---

## 7) Reprodukálható futtatási sorrend

1. `analysis/01_Database_Building/scripts/ascii_faers_to_parquet.py`
2. `analysis/01_Database_Building/scripts/build_faers_duckdb.py`
3. `analysis/01_Database_Building/scripts/apply_faers_clean_views.py` (ha referencia vagy SQL logika változott)
4. `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql` (strukturális ág)
5. `analysis/01_Database_Building/scripts/sql/ml_case_features.sql` (prediktív feature tábla)
6. `analysis/03_Predictive_Model/Predictive_Model.ipynb` (modellezési folyamat)

---

## 8) Kimenetek és artefaktok (mit érdemes verziózni)

- SQL források (`analysis/01_Database_Building/scripts/sql/*.sql`)
- Pipeline és utility scriptek (`analysis/01_Database_Building/scripts/*.py`)
- Dokumentáció (`docs/*.md`)
- Notebook logika (`analysis/03_Predictive_Model/Predictive_Model.ipynb`)
- Modellfájlok és exportok (`analysis/Exports/Predictive Model and Model Drift/*`) csak akkor, ha a projektfolyamat ezt elvárja.

Ajánlás:

- A nagy bináris fájlokat (képek, joblib, xlsx) célszerű külön szabály szerint kezelni (pl. release artifact, nem kötelező minden iterációban verziózni).

---

## 9) Minőségbiztosítási checklist

- Ugyanazt az időablakot használja minden ág.
- A `*_clean` nézetek sor- és kulcskonzisztenciája rendben van.
- A split csak pre-COVID adatokon történik, stratifikáltan.
- Nincs leakage a preprocessing vagy feature kiválasztás során.
- A final tesztértékelés külön halmazon történik.
- Drift metrikák azonos definícióval készülnek minden COVID fázisra.
- SHAP elemzés csak a végső modell értelmezését szolgálja, nem modellválasztást.

---

## 10) Tipikus hibák és megelőzés

- **Dátumparse hiba (`fda_dt`)** -> hibás fázisbesorolás.
  - Megelőzés: parse arány és null arány ellenőrzése.
- **Referenciafájl változás** -> fókusz jelölés eltérése.
  - Megelőzés: referencia verzió jelölése a futtatásnál.
- **Notebook újrafuttatás részben** -> inkonzisztens kimenetek.
  - Megelőzés: kulcscellák sorrendben futtatása, output mappa tiszta állapotból.
- **Metrikák félreértelmezése osztályaránytalanságnál**.
  - Megelőzés: PR-AUC, recall, precision és confusion matrix együtt értelmezendő.

---

## Rövid összegzés

A módszertan három pillére:

1. stabil és közös adatalap (`*_clean` nézetek),
2. elkülönített strukturális és prediktív elemzési ág,
3. időalapú, leakage-mentes modellezés final teszttel és drift ellenőrzéssel.

Ez biztosítja, hogy az eredmények ne csak jók legyenek, hanem szakmailag védhetők és reprodukálhatók is.
