# 3. Prediktív modellezési módszertan: feature tábla -> modell -> drift -> magyarázhatóság

Ez a dokumentum a teljes prediktív ágat írja le részletesen a feature tábla előállításától a modellkiválasztáson át az időbeli teljesítmény-ellenőrzésig. A cél egy reprodukálható, értelmezhető bináris klasszifikációs pipeline halálos kimenetel (`DE`) becslésére.

Kapcsolódó, bővebb end-to-end leírás: `docs/04_END_TO_END_METHODS_STEP_BY_STEP.md`.

---

## Elemzési cél

- Célváltozó: `outcome_death` (1, ha az esethez `DE` outcome tartozik).
- Granularitás: egy sor = egy `primaryid`.
- Fókusz: pre-COVID időszakon tanított modell külső értékelése COVID fázisokra.

---

## End-to-end folyamat

```
processed/faers.duckdb
  (tisztított nézetek)
        |
        v
analysis/01_Database_Building/scripts/sql/ml_case_features.sql
        |
        v
ml_case_features
        |
        v
analysis/03_Predictive_Model/Predictive_Model.ipynb
        |
        +--> EDA + tisztítás
        +--> több modell + tuning
        +--> végső modell kijelölés + független teszt
        +--> drift értékelés időszakonként
        +--> SHAP értelmezhetőség
```

---

## Használt könyvtárak

### Adatkezelés és adatbázis

| Könyvtár | Hol használjuk | Funkció |
|----------|----------------|---------|
| `duckdb` | notebook elején | `ml_case_features` beolvasása közvetlen SQL-lekérdezéssel |
| `pandas` | teljes notebook | táblás transzformációk, feature/target kezelés, riportok |
| `numpy` | teljes notebook | numerikus műveletek, küszöb- és metrika számítás |
| `pathlib` | kimeneti blokkok | platformfüggetlen útvonalkezelés és mappastruktúra |

### Statisztika és vizualizáció

| Könyvtár | Hol használjuk | Funkció |
|----------|----------------|---------|
| `scipy.stats` | korrelációs és statisztikai blokkok | pont-biseriális korreláció, kiegészítő statisztikai tesztek |
| `matplotlib` | EDA, diagnosztikai ábrák | eloszlások, görbék, mátrixok vizualizálása |

### Modellépítés és értékelés (scikit-learn)

| Modul | Szerep |
|-------|--------|
| `train_test_split`, `StratifiedKFold`, `RandomizedSearchCV` | felosztás, validáció, hiperparaméter keresés |
| `Pipeline`, `ColumnTransformer` | reprodukálható preprocessing + modell egyben |
| `SimpleImputer`, `OneHotEncoder`, `StandardScaler` | hiányzáskezelés és kódolás/skálázás |
| `LogisticRegression`, `RandomForestClassifier` | baseline és optimalizált modelljelöltek |
| `classification_report`, `confusion_matrix`, `roc_curve`, `precision_recall_curve` | részletes validációs és teszt diagnosztika |
| `roc_auc_score`, `average_precision_score` | fő döntési metrikák (ROC-AUC, PR-AUC) |

### Kiegészítő ML

| Könyvtár | Szerep |
|----------|--------|
| `xgboost` (`XGBClassifier`) | gradiens boosting baseline/összehasonlító modell |
| `shap` | kiválasztott modell lokális és globális magyarázata |
| `joblib` | pipeline-ok és keresési objektumok mentése/visszatöltése |

### Export és ábrák

| Könyvtár | Szerep |
|----------|--------|
| `matplotlib` | metrika- és konfúziós ábrák mentése |
| `openpyxl` | többlapos Excel export (`pd.ExcelWriter`) |

---

## Verziózási és reprodukálhatósági megjegyzés

- A módszertan dokumentálásához a függőségek minimumverziói a `requirements.txt` fájlban rögzítettek.
- A prediktív ág szempontjából kulcsfontosságú csomagok:
  - `scikit-learn>=1.2.0`
  - `xgboost>=2.0.0`
  - `shap>=0.43.0`
  - `scipy>=1.10.0`
  - `matplotlib>=3.6.0`
- Megjegyzés: a modellkönyvtárak a notebookban jelennek meg, nem az `analysis/01_Database_Building/scripts/*.py` adatépítő scriptekben.

---

## Feature engineering SQL szinten

**Fájl:** `analysis/01_Database_Building/scripts/sql/ml_case_features.sql`

### Forrástáblák

- `demo_clean`
- `drug_clean`
- `reac_clean`
- `outc_clean`
- `indi_clean`
- `ther_clean`
- `rpsr_clean`

### Kimeneti szerződés

- A végső `SELECT` lista rögzíti a modell bemeneti oszlopait.
- A célváltozó (`outcome_death`) explicit módon számolt.
- Az aggregáció úgy történik, hogy egy `primaryid` pontosan egy rekordot adjon.

### Fő feature csoportok

- demográfiai és időzítési jellemzők,
- gyógyszerszám és szerepkör-jelzők,
- reakció és indikáció számlálók,
- outcome-kapcsolódó súlyossági proxyk,
- jelentőforrás mintázatok.

---

## Notebook alapú modellezési folyamat részletesen

**Fájl:** `analysis/03_Predictive_Model/Predictive_Model.ipynb`

### 1) Betöltés és kezdeti sanity check

1. `SELECT * FROM ml_case_features` a DuckDB-ből.
2. Oszlopszám, rekordszám, target arány ellenőrzése.
3. Alaptípusok és hiányzási mintázat feltérképezése.

### 2) Adattisztítás és preprocessing stratégia

1. Magas hiányú oszlopok célzott eldobása.
2. Numerikus és kategorikus oszlopok külön pipeline-ban kezelése.
3. Imputáció és szükséges kódolások beépítése az `sklearn` pipeline-ba.
4. Adatszivárgás-kockázatos mezők kizárása, ha módszertanilag indokolt.

Kiemelés a feature forrásról:

- A case-univerzum a tisztított nézetekből (`demo_clean`) származik.
- A gyógyszer-feature aggregáció az SQL-ben a nyers `drug` táblából történik, hogy a nem-PS szerepkódok információja (pl. `SS`, `C`, `I`) se vesszen el.

### 3) Exploráció és előzetes fontosságvizsgálat

1. Alap EDA (eloszlások, target-kapcsolat).
2. Előzetes random forest fontosság, kizárólag orientációs célra.
3. Feature-space finomítása a fő modellezés előtt.

### 4) Modelljelöltek és hiperparaméterezés

1. Pre-COVID adatrész kiválasztása tanításra/validációra/tesztre (stratifikált split).
2. Több modell párhuzamos összehasonlítása (LR, RF, XGB).
3. `RandomizedSearchCV` alapú tuning.
4. Egységes metrikák mentén végső modell kiválasztása.

### 5) Végső modell kijelölése és független teszt

1. A validáció alapján az optimalizált Random Forest kijelölése.
2. Független pre-COVID teszthalmazos értékelés (`X_test`, `y_test`).
3. Tesztmetrikák és teszt-görbék exportja külön output mappába.

### 6) Időbeli drift értékelés

1. A kiválasztott, pre-COVID-on fejlesztett végső modell COVID fázisokra külön fut.
2. Metrikák fázisonként összevetve.
3. Teljesítményromlás dokumentálása azonos metrikakészlettel.

### 7) SHAP-alapú magyarázat

1. `TreeExplainer` a végső faalapú modellre.
2. Stratifikált mintákon globális és lokális értelmezés.
3. Időszakok közötti feature-hatás eltérések vizsgálata.

---

## Validációs és minőségbiztosítási checklist

- A tanító és értékelő időszakok szétválasztása módszertanilag tiszta.
- A preprocessing pipeline train-only fitet használ.
- A pre-COVID adatok train/validation/test felosztása stratifikáltan történik.
- A target számítása egyértelműen reprodukálható SQL-ből.
- A final modell tesztértékelése független, tuningban nem használt halmazon történik.
- A metrikák minden fázisra konzisztens számítással készülnek (ROC-AUC, PR-AUC, precision, recall, F1, confusion matrix).
- A SHAP értelmezés nem helyettesíti a teljesítménymutatókat, csak kiegészíti.

---

## Mi nem része ennek az ágnak

- Strukturális SQL-összehasonlító ág: `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql` (`02_STRUCTURAL_ANALYSIS.md`).
- Nyers adatbetöltési és tisztítási alapréteg: `01_DATA_PIPELINE.md`.

---

## Rövid összegzés

A prediktív ág célja nem csak a magas pontosság, hanem az időben stabil, értelmezhető és reprodukálható klasszifikáció. A módszertan kulcsa a közös tisztított adatbázisréteg, a szigorú időalapú értékelés, a kontrollált könyvtárkörnyezet és a modellmagyarázhatóság együttes alkalmazása.
