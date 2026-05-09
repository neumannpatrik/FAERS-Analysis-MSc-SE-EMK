# 2. Strukturális elemzési módszertan: időszakok, fókusz gyógyszerek, ATC-szintek

Ez a dokumentum a strukturális elemzési ágat írja le részletesen. A cél nem predikció, hanem annak kvantitatív feltárása, hogy a jelentési mintázat hogyan változik időszakok szerint, különösen a COVID-fókusz gyógyszeres esetek mentén.

---

## Elemzési célok

- Időszakok közötti szerkezeti eltérések mérése ugyanazon tisztított esethalmazon.
- Fókusz gyógyszeres jelentések arányváltozásának követése.
- ATC-rendszer szerinti bontások és trendek előállítása.
- Összesítő táblák létrehozása a szakdolgozati riportoláshoz.

---

## Folyamat áttekintése

```
processed/faers.duckdb
  (demo_clean, drug_clean, ... + referencia táblák)
        |
        v
analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql
        |
        +--> temp táblák
        +--> summary_* táblák
        +--> időbeli és ATC bontású aggregátumok
        |
        v
analysis/02_Model_Drift/Model_Drift_Analysis.ipynb
        |
        v
CSV / táblázatos export a dolgozathoz
```

---

## Használt könyvtárak és eszközök

| Technológia | Hol használjuk | Mire használjuk |
|-------------|----------------|-----------------|
| DuckDB SQL | `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql` | Nagy volumenű aggregációk, időbeli bontások, köztes táblák |
| DuckDB engine (`duckdb` Python csomag) | SQL futtatás CLI-ból vagy scriptből | Gyors, lokális analitikai futtatás |
| Jupyter Notebook | `analysis/02_Model_Drift/Model_Drift_Analysis.ipynb` | Lekérdezési eredmények célzott exportja és formázása |
| Pandas | notebook exportcellák | Táblák mentése CSV-be, kisebb utófeldolgozás |

---

## Módszertani fókusz (szakdolgozati szempontból)

- Ez az ág leíró-statisztikai összehasonlítást végez, nem predikciót.
- A számítások elsődlegesen SQL-ben történnek, ezért az eredmények auditálhatók és könnyen újraszámolhatók.
- A notebook itt elsősorban riportolási és export szerepet kap, nem modelltanítást.
- A strukturális eredmények közvetlenül a `demo_clean`/`drug_clean` alapra épülnek, így konzisztensen összevethetők a prediktív ággal.

---

## Központi SQL pipeline részletesen

**Fájl:** `analysis/01_Database_Building/scripts/sql/FAERS_EDA_QUERY.sql`

### 1) Kiinduló adatréteg

- `demo_clean`: dátum és fázis meta.
- `drug_clean`: PS szerepkódú gyógyszer rekordok.
- `ref_covid_focus_drugs`: fókusz gyógyszerlista.

### 2) Köztes táblák (temp layer)

A script több ideiglenes táblát épít fel, tipikusan:

- alap gyógyszeres tábla (`tmp_drug_base` jelleg),
- időszak-címkézett változat,
- ATC-szintű és napi/havi aggregátum előkészítések.

Ezek célja, hogy az összetett logikát kis, ellenőrizhető egységekre bontsa.

### 3) Fő aggregációk és összehasonlítások

- időszakonkénti esetszámok,
- fókusz vs. nem fókusz arányok,
- ATC hierarchia szerinti csoportosított mutatók,
- summary táblák a riportolási réteg számára.

### 4) Eredménytáblák

Az SQL script végén létrejövő `summary_*` struktúrák adják a dolgozati táblák közvetlen forrását.

---

## Elemzési módszertani megfontolások

### Miért ugyanarra a tisztított esethalmazra építünk?

- Összehasonlíthatóság: minden időszak azonos adatminőségi szűrőn megy át.
- Torzításcsökkentés: deduplikálás és dátumvalidálás egységesen történik.
- Konzisztencia: strukturális és prediktív ágak között közös alapadat marad.

### Miért SQL-központú a strukturális ág?

- A csoportosító és aggregációs logika deklaratív módon jobban auditálható.
- Temp táblákkal a pipeline köztes állapotai visszaellenőrizhetők.
- Nagy adatmennyiség esetén is hatékony és reprodukálható.

---

## Exportfolyamat a szakdolgozati táblákhoz

**Fájl:** `analysis/02_Model_Drift/Model_Drift_Analysis.ipynb`

1. Előfeltétel: a teljes `FAERS_EDA_QUERY.sql` sikeresen lefutott.
2. A notebook beolvassa a `summary_*` táblákat.
3. Tisztítja és rendezett formában exportálja őket.
4. A kimeneti CSV-k közvetlenül beemelhetők a dolgozati táblázatokba.

---

## Ellenőrzési és validációs checklist

- Megvannak-e a várt `summary_*` táblák?
- Rekordszámok illeszkednek-e a várható időszakhatárokhoz?
- Fókusz gyógyszer flag-ek nem null aránya megfelel-e a referenciafájl logikájának?
- Van-e jelentős, magyarázat nélküli ugrás napi/havi trendben?

---

## Mi nem része ennek a dokumentumnak

- `analysis/01_Database_Building/scripts/sql/ml_case_features.sql` és `analysis/03_Predictive_Model/Predictive_Model.ipynb` (prediktív modellezési ág).
- Nyers FAERS konverzió és alap tisztítás (lásd `01_DATA_PIPELINE.md`).

---

## Rövid összegzés

A strukturális ág célja idősoros és szerkezeti különbségek stabil, SQL-alapú mérése a közös tisztított esethalmazból. Az itt előállított összesítések a szakdolgozat leíró és összehasonlító fejezeteinek elsődleges adatforrásai.
