-- FAERS: makró + tisztított nézetek
-- Elemzéshez használd a *_clean nézeteket; a nyers demo/drug/… táblák negyedéves unió + verzió-duplák.
-- Dedup: ugyanarra a caseid-re (kanonikus kulcs) a legnagyobb FAERS caseversion marad; döntetlen: primaryid.
-- covid_phase: fda_dt parse + 2019-09-11 .. 2021-03-10
-- Futtatás: python analysis/01_Database_Building/scripts/apply_faers_clean_views.py

CREATE OR REPLACE MACRO faers_other(x) AS (
  CASE
    WHEN x IS NULL THEN 'N/A'
    WHEN LENGTH(TRIM(CAST(x AS VARCHAR))) = 0 THEN 'N/A'
    ELSE TRIM(CAST(x AS VARCHAR))
  END
);

-- Csak kanonikus nem; egyébként NULL (UNK/N/A/üres → nem kategorikus label).
CREATE OR REPLACE MACRO faers_sex(x) AS (
  CASE
    WHEN UPPER(TRIM(CAST(x AS VARCHAR))) = 'M' THEN 'M'
    WHEN UPPER(TRIM(CAST(x AS VARCHAR))) = 'F' THEN 'F'
    ELSE NULL
  END
);

CREATE OR REPLACE MACRO faers_reporter_country(x) AS faers_other(x);

-- Parquet UNION után caseid/primaryid lehet DOUBLE → '12445301.0' vs '12445301'; egy kulcsra húzzuk össze.
CREATE OR REPLACE MACRO faers_join_key(x) AS (
  COALESCE(
    CAST(TRY_CAST(TRIM(CAST(x AS VARCHAR)) AS BIGINT) AS VARCHAR),
    NULLIF(TRIM(CAST(x AS VARCHAR)), '')
  )
);

DROP VIEW IF EXISTS demo_clean;
CREATE VIEW demo_clean AS
WITH prep AS (
  SELECT
    *,
    faers_join_key(caseid) AS _caseid_k,
    TRY_CAST(
      strptime(
        CASE WHEN LENGTH(TRIM(fda_dt)) >= 8 THEN SUBSTR(TRIM(fda_dt), 1, 8) ELSE NULL END,
        '%Y%m%d'
      ) AS DATE
    ) AS _fda_d
  FROM demo
),
one_row_per_case AS (
  SELECT *
  FROM prep
  WHERE _caseid_k IS NOT NULL
    AND LENGTH(_caseid_k) > 0
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY _caseid_k
    ORDER BY
      TRY_CAST(TRIM(CAST(caseversion AS VARCHAR)) AS BIGINT) DESC NULLS LAST,
      faers_join_key(primaryid) DESC
  ) = 1
)
SELECT
  faers_join_key(primaryid) AS primaryid,
  _caseid_k AS caseid,
  faers_other(caseversion) AS caseversion,
  faers_other(i_f_code) AS i_f_code,
  faers_other(event_dt) AS event_dt,
  faers_other(mfr_dt) AS mfr_dt,
  faers_other(init_fda_dt) AS init_fda_dt,
  fda_dt,
  faers_other(rept_cod) AS rept_cod,
  faers_other(auth_num) AS auth_num,
  faers_other(mfr_num) AS mfr_num,
  faers_other(mfr_sndr) AS mfr_sndr,
  faers_other(lit_ref) AS lit_ref,
  faers_other(age) AS age,
  faers_other(age_cod) AS age_cod,
  faers_other(age_grp) AS age_grp,
  faers_sex(sex) AS sex,
  faers_other(e_sub) AS e_sub,
  faers_other(wt) AS wt,
  faers_other(wt_cod) AS wt_cod,
  faers_other(rept_dt) AS rept_dt,
  faers_other(to_mfr) AS to_mfr,
  faers_other(occp_cod) AS occp_cod,
  faers_reporter_country(reporter_country) AS reporter_country,
  faers_other(occr_country) AS occr_country,
  faers_other(source_file) AS source_file,
  faers_other(ascii_period) AS ascii_period,
  CASE WHEN _fda_d IS NULL THEN NULL ELSE CAST(year(_fda_d) AS INTEGER) END AS report_year,
  CASE
    WHEN _fda_d BETWEEN DATE '2019-09-11' AND DATE '2020-03-10' THEN 'Pandémia előtti időszak'
    WHEN _fda_d BETWEEN DATE '2020-03-11' AND DATE '2020-09-10' THEN 'Első félév (WHO járványnak nyilvánítás)'
    WHEN _fda_d BETWEEN DATE '2020-09-11' AND DATE '2021-03-10' THEN 'Második félév'
  END AS covid_phase
FROM one_row_per_case
WHERE _fda_d IS NOT NULL
  AND _fda_d BETWEEN DATE '2019-09-11' AND DATE '2021-03-10';

DROP VIEW IF EXISTS drug_clean;
CREATE VIEW drug_clean AS
SELECT
  faers_join_key(d.primaryid) AS primaryid,
  faers_join_key(d.caseid) AS caseid,
  faers_other(d.drug_seq) AS drug_seq,
  faers_other(d.role_cod) AS role_cod,
  faers_other(d.drugname) AS drugname,
  faers_other(d.prod_ai) AS prod_ai,
  faers_other(d.val_vbm) AS val_vbm,
  faers_other(d.route) AS route,
  faers_other(d.dose_vbm) AS dose_vbm,
  faers_other(d.cum_dose_chr) AS cum_dose_chr,
  faers_other(d.cum_dose_unit) AS cum_dose_unit,
  faers_other(d.dechal) AS dechal,
  faers_other(d.rechal) AS rechal,
  faers_other(d.lot_num) AS lot_num,
  faers_other(d.exp_dt) AS exp_dt,
  faers_other(d.nda_num) AS nda_num,
  faers_other(d.dose_amt) AS dose_amt,
  faers_other(d.dose_unit) AS dose_unit,
  faers_other(d.dose_form) AS dose_form,
  faers_other(d.dose_freq) AS dose_freq
FROM drug AS d
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(d.primaryid)
  )
  AND UPPER(TRIM(CAST(d.role_cod AS VARCHAR))) = 'PS';

DROP VIEW IF EXISTS reac_clean;
CREATE VIEW reac_clean AS
SELECT
  faers_join_key(r.primaryid) AS primaryid,
  faers_join_key(r.caseid) AS caseid,
  faers_other(r.reaction_seq) AS reaction_seq,
  faers_other(r.pt) AS pt,
  faers_other(r.drug_rec_act) AS drug_rec_act
FROM reac AS r
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(r.primaryid)
  );

DROP VIEW IF EXISTS outc_clean;
CREATE VIEW outc_clean AS
SELECT
  faers_join_key(o.primaryid) AS primaryid,
  faers_join_key(o.caseid) AS caseid,
  faers_other(o.outc_cod) AS outc_cod
FROM outc AS o
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(o.primaryid)
  );

DROP VIEW IF EXISTS indi_clean;
CREATE VIEW indi_clean AS
SELECT
  faers_join_key(i.primaryid) AS primaryid,
  faers_join_key(i.caseid) AS caseid,
  faers_other(i.indi_drug_seq) AS indi_drug_seq,
  faers_other(i.indi_pt) AS indi_pt
FROM indi AS i
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(i.primaryid)
  );

DROP VIEW IF EXISTS ther_clean;
CREATE VIEW ther_clean AS
SELECT
  faers_join_key(t.primaryid) AS primaryid,
  faers_join_key(t.caseid) AS caseid,
  faers_other(t.dsg_drug_seq) AS dsg_drug_seq,
  faers_other(t.start_dt) AS start_dt,
  faers_other(t.end_dt) AS end_dt,
  faers_other(t.dur) AS dur,
  faers_other(t.dur_cod) AS dur_cod
FROM ther AS t
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(t.primaryid)
  );

DROP VIEW IF EXISTS rpsr_clean;
CREATE VIEW rpsr_clean AS
SELECT
  faers_join_key(r.primaryid) AS primaryid,
  faers_join_key(r.caseid) AS caseid,
  faers_other(r.rpsr_cod) AS rpsr_cod
FROM rpsr AS r
WHERE EXISTS (
    SELECT 1 FROM demo_clean dc WHERE dc.primaryid = faers_join_key(r.primaryid)
  );
