-- FAERS case-level modeling table (DuckDB)
-- Optimized, staged build based on FAERS clean views.
-- 1 row = 1 primaryid; target is derived only from outc_clean.

SET preserve_insertion_order = false;

-- Tune manually if needed based on machine capacity.
 SET threads = 4;
 SET memory_limit = '8GB';

-- ==========================================================
-- 1) Case universe (demo_features)
-- ==========================================================
CREATE OR REPLACE TEMP TABLE _case_universe AS
WITH demo_base AS (
  SELECT
    d.primaryid,
    d.age,
    d.age_cod,
    d.sex,
    d.occr_country,
    d.rept_cod,
    d.report_year,
    d.covid_phase,
    d.occp_cod,
    TRY_CAST(TRIM(CAST(d.wt AS VARCHAR)) AS DOUBLE) AS wt_num,
    UPPER(TRIM(CAST(d.wt_cod AS VARCHAR))) AS wt_cod_norm,
    TRY_CAST(TRIM(CAST(d.age AS VARCHAR)) AS DOUBLE) AS age_num,
    UPPER(TRIM(CAST(d.age_cod AS VARCHAR))) AS age_cod_norm,
    COALESCE(
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.event_dt AS VARCHAR))) >= 8 THEN SUBSTR(TRIM(CAST(d.event_dt AS VARCHAR)), 1, 8) END, '%Y%m%d') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.event_dt AS VARCHAR))) >= 6 THEN SUBSTR(TRIM(CAST(d.event_dt AS VARCHAR)), 1, 6) END, '%Y%m') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.event_dt AS VARCHAR))) >= 4 THEN SUBSTR(TRIM(CAST(d.event_dt AS VARCHAR)), 1, 4) END, '%Y') AS DATE)
    ) AS event_date,
    COALESCE(
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.rept_dt AS VARCHAR))) >= 8 THEN SUBSTR(TRIM(CAST(d.rept_dt AS VARCHAR)), 1, 8) END, '%Y%m%d') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.rept_dt AS VARCHAR))) >= 6 THEN SUBSTR(TRIM(CAST(d.rept_dt AS VARCHAR)), 1, 6) END, '%Y%m') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.rept_dt AS VARCHAR))) >= 4 THEN SUBSTR(TRIM(CAST(d.rept_dt AS VARCHAR)), 1, 4) END, '%Y') AS DATE)
    ) AS rept_date,
    COALESCE(
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.init_fda_dt AS VARCHAR))) >= 8 THEN SUBSTR(TRIM(CAST(d.init_fda_dt AS VARCHAR)), 1, 8) END, '%Y%m%d') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.init_fda_dt AS VARCHAR))) >= 6 THEN SUBSTR(TRIM(CAST(d.init_fda_dt AS VARCHAR)), 1, 6) END, '%Y%m') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(d.init_fda_dt AS VARCHAR))) >= 4 THEN SUBSTR(TRIM(CAST(d.init_fda_dt AS VARCHAR)), 1, 4) END, '%Y') AS DATE)
    ) AS init_fda_date
  FROM demo_clean AS d
),
demo_features AS (
  SELECT
    primaryid,
    sex,
    occr_country,
    rept_cod,
    report_year,
    covid_phase,
    CASE
      WHEN NULLIF(TRIM(CAST(occp_cod AS VARCHAR)), '') IS NULL THEN NULL
      WHEN UPPER(TRIM(CAST(occp_cod AS VARCHAR))) IN ('N/A', 'UNK', 'UNKNOWN') THEN NULL
      ELSE TRIM(CAST(occp_cod AS VARCHAR))
    END AS occp_cod,
    CASE
      WHEN age_num IS NULL THEN NULL
      WHEN age_cod_norm IN ('YR', 'YR(S)', 'YEAR', 'YEARS') THEN age_num
      WHEN age_cod_norm IN ('MON', 'MONTH', 'MONTHS') THEN age_num / 12.0
      WHEN age_cod_norm IN ('WK', 'WEEK', 'WEEKS') THEN age_num / 52.1429
      WHEN age_cod_norm IN ('DY', 'DAY', 'DAYS') THEN age_num / 365.25
      WHEN age_cod_norm IN ('HR', 'HOUR', 'HOURS') THEN age_num / (24.0 * 365.25)
      WHEN age_cod_norm IN ('DEC', 'DECADE', 'DECADES') THEN age_num * 10.0
      ELSE NULL
    END AS age_years,
    CASE
      WHEN wt_num IS NULL THEN NULL
      WHEN wt_cod_norm IN ('KG', 'KGS', 'KILOGRAM', 'KILOGRAMS') THEN wt_num
      WHEN wt_cod_norm IN ('LBS', 'LB', 'POUND', 'POUNDS') THEN wt_num * 0.453592
      WHEN wt_cod_norm IN ('G', 'GRAM', 'GRAMS') THEN wt_num / 1000.0
      ELSE NULL
    END AS weight_kg,
    event_date,
    rept_date,
    init_fda_date
  FROM demo_base
)
SELECT
  primaryid,
  sex,
  occr_country,
  rept_cod,
  report_year,
  covid_phase,
  occp_cod,
  -- Single age signal for modeling: normalized to years (NULL if unit unknown / unsupported).
  age_years,
  weight_kg,
  date_diff('day', event_date, rept_date) AS reporting_delay_days,
  date_diff('day', event_date, init_fda_date) AS fda_receipt_delay_days
FROM demo_features;

-- ==========================================================
-- 2) Target (outc only)
-- ==========================================================
CREATE OR REPLACE TEMP TABLE _target AS
SELECT
  u.primaryid,
  CASE
    WHEN MAX(CASE WHEN UPPER(TRIM(CAST(o.outc_cod AS VARCHAR))) = 'DE' THEN 1 ELSE 0 END) = 1
      THEN 1
    ELSE 0
  END AS outcome_death
FROM _case_universe AS u
LEFT JOIN outc_clean AS o
  ON o.primaryid = u.primaryid
GROUP BY u.primaryid;

-- ==========================================================
-- 3) Drug/Reac/Indi/Ther/Rpsr features (restricted to universe)
-- ==========================================================
CREATE OR REPLACE TEMP TABLE _drug_features AS
WITH drug_row AS (
  SELECT
    d.primaryid,
    d.drugname,
    d.role_cod,
    d.route,
    d.dose_amt,
    d.dose_unit,
    -- Kulcsszavas osztályok: prod_ai elsődleges, üres esetén drugname (szabad szöveg, LIKE illesztés).
    LOWER(TRIM(COALESCE(
      NULLIF(TRIM(CAST(d.prod_ai AS VARCHAR)), ''),
      TRIM(CAST(d.drugname AS VARCHAR))
    ))) AS match_txt
  FROM _case_universe AS u
  INNER JOIN drug AS d
    ON u.primaryid = d.primaryid
)
SELECT
  primaryid,
  COUNT(DISTINCT NULLIF(TRIM(CAST(drugname AS VARCHAR)), '')) AS n_distinct_drugs,
  SUM(CASE WHEN UPPER(TRIM(CAST(role_cod AS VARCHAR))) = 'PS' THEN 1 ELSE 0 END) AS n_suspect_drugs,
  SUM(CASE WHEN UPPER(TRIM(CAST(role_cod AS VARCHAR))) = 'SS' THEN 1 ELSE 0 END) AS n_secondary_suspect_drugs,
  SUM(CASE WHEN UPPER(TRIM(CAST(role_cod AS VARCHAR))) = 'C' THEN 1 ELSE 0 END) AS n_concomitant_drugs,
  SUM(CASE WHEN UPPER(TRIM(CAST(role_cod AS VARCHAR))) = 'I' THEN 1 ELSE 0 END) AS n_interacting_drugs,
  COUNT(DISTINCT NULLIF(TRIM(CAST(route AS VARCHAR)), '')) AS n_routes,
  MAX(CASE
    WHEN UPPER(TRIM(CAST(route AS VARCHAR))) IN ('ORAL', 'PO', 'BY MOUTH', 'MOUTH')
      OR UPPER(TRIM(CAST(route AS VARCHAR))) LIKE '%ORAL%'
      OR UPPER(TRIM(CAST(route AS VARCHAR))) LIKE '%BY MOUTH%'
    THEN 1 ELSE 0
  END) AS has_oral_route,
  MAX(CASE WHEN UPPER(TRIM(CAST(route AS VARCHAR))) IN ('IV', 'INTRAVENOUS', 'INTRAVENOUS DRIP', 'INTRAVENOUS BOLUS') THEN 1 ELSE 0 END) AS has_iv_route,
  MAX(CASE
    WHEN UPPER(TRIM(CAST(route AS VARCHAR))) LIKE '%INTRAMUSCULAR%'
      OR UPPER(TRIM(CAST(route AS VARCHAR))) IN ('IM', 'I.M.')
    THEN 1 ELSE 0 END) AS has_intramuscular_route,
  MAX(CASE
    WHEN UPPER(TRIM(CAST(route AS VARCHAR))) LIKE '%SUBCUTAN%'
      OR UPPER(TRIM(CAST(route AS VARCHAR))) IN ('SC', 'S.C.')
    THEN 1 ELSE 0 END) AS has_subcutaneous_route,
  MAX(CASE
    WHEN NULLIF(TRIM(CAST(dose_amt AS VARCHAR)), '') IS NOT NULL
      AND TRY_CAST(TRIM(CAST(dose_amt AS VARCHAR)) AS DOUBLE) IS NOT NULL
    THEN 1 ELSE 0 END) AS has_dose_amt,
  MAX(TRY_CAST(TRIM(CAST(dose_amt AS VARCHAR)) AS DOUBLE)) AS max_dose_amt,
  COUNT(DISTINCT NULLIF(TRIM(CAST(dose_unit AS VARCHAR)), '')) AS n_distinct_dose_units,
  MAX(CASE
    WHEN match_txt LIKE '%opioid%'
      OR match_txt LIKE '%morphine%'
      OR match_txt LIKE '%fentanyl%'
      OR match_txt LIKE '%oxycodone%'
      OR match_txt LIKE '%hydrocodone%'
      OR match_txt LIKE '%tramadol%'
      OR match_txt LIKE '%methadone%'
    THEN 1 ELSE 0 END) AS has_opioid,
  MAX(CASE
    WHEN match_txt LIKE '%anticoagulant%'
      OR match_txt LIKE '%warfarin%'
      OR match_txt LIKE '%apixaban%'
      OR match_txt LIKE '%rivaroxaban%'
      OR match_txt LIKE '%dabigatran%'
      OR match_txt LIKE '%heparin%'
    THEN 1 ELSE 0 END) AS has_anticoagulant,
  MAX(CASE
    WHEN match_txt LIKE '%chemo%'
      OR match_txt LIKE '%cytoxan%'
      OR match_txt LIKE '%cyclophosphamide%'
      OR match_txt LIKE '%cisplatin%'
      OR match_txt LIKE '%carboplatin%'
      OR match_txt LIKE '%doxorubicin%'
    THEN 1 ELSE 0 END) AS has_chemotherapy,
  MAX(CASE
    WHEN match_txt LIKE '%amoxicillin%'
      OR match_txt LIKE '%azithromycin%'
      OR match_txt LIKE '%clarithromycin%'
      OR match_txt LIKE '%ceftriaxone%'
      OR match_txt LIKE '%cefuroxime%'
      OR match_txt LIKE '%ciprofloxacin%'
      OR match_txt LIKE '%levofloxacin%'
      OR match_txt LIKE '%moxifloxacin%'
      OR match_txt LIKE '%doxycycline%'
      OR match_txt LIKE '%vancomycin%'
      OR match_txt LIKE '%meropenem%'
      OR match_txt LIKE '%piperacillin%'
      OR match_txt LIKE '%tazobactam%'
      OR match_txt LIKE '%metronidazole%'
    THEN 1 ELSE 0 END) AS has_antibiotic,
  MAX(CASE
    WHEN match_txt LIKE '%remdesivir%'
      OR match_txt LIKE '%ritonavir%'
      OR match_txt LIKE '%lopinavir%'
      OR match_txt LIKE '%nirmatrelvir%'
      OR match_txt LIKE '%molnupiravir%'
      OR match_txt LIKE '%favipiravir%'
      OR match_txt LIKE '%acyclovir%'
      OR match_txt LIKE '%valacyclovir%'
      OR match_txt LIKE '%oseltamivir%'
    THEN 1 ELSE 0 END) AS has_antiviral,
  MAX(CASE
    WHEN match_txt LIKE '%dexamethasone%'
      OR match_txt LIKE '%dexamethason%'
      OR match_txt LIKE '%prednisone%'
      OR match_txt LIKE '%prednisolone%'
      OR match_txt LIKE '%methylprednisolone%'
      OR match_txt LIKE '%hydrocortisone%'
      OR match_txt LIKE '%budesonide%'
    THEN 1 ELSE 0 END) AS has_corticosteroid,
  MAX(CASE
    WHEN match_txt LIKE '%tocilizumab%'
      OR match_txt LIKE '%baricitinib%'
      OR match_txt LIKE '%anakinra%'
      OR match_txt LIKE '%sarilumab%'
      OR match_txt LIKE '%ruxolitinib%'
      OR match_txt LIKE '%infliximab%'
      OR match_txt LIKE '%adalimumab%'
      OR match_txt LIKE '%rituximab%'
    THEN 1 ELSE 0 END) AS has_immunomodulator,
  MAX(CASE
    WHEN match_txt LIKE '%cisplatin%'
      OR match_txt LIKE '%carboplatin%'
      OR match_txt LIKE '%oxaliplatin%'
      OR match_txt LIKE '%cyclophosphamide%'
      OR match_txt LIKE '%doxorubicin%'
      OR match_txt LIKE '%paclitaxel%'
      OR match_txt LIKE '%docetaxel%'
      OR match_txt LIKE '%methotrexate%'
      OR match_txt LIKE '%fluorouracil%'
      OR match_txt LIKE '%capecitabine%'
      OR match_txt LIKE '%pembrolizumab%'
      OR match_txt LIKE '%nivolumab%'
    THEN 1 ELSE 0 END) AS has_antineoplastic,
  MAX(CASE
    WHEN match_txt LIKE '%insulin%'
      OR match_txt LIKE '%metformin%'
      OR match_txt LIKE '%glipizide%'
      OR match_txt LIKE '%gliclazide%'
      OR match_txt LIKE '%sitagliptin%'
      OR match_txt LIKE '%empagliflozin%'
      OR match_txt LIKE '%dapagliflozin%'
      OR match_txt LIKE '%semaglutide%'
      OR match_txt LIKE '%liraglutide%'
    THEN 1 ELSE 0 END) AS has_diabetes_drug,
  MAX(CASE
    WHEN match_txt LIKE '%metoprolol%'
      OR match_txt LIKE '%bisoprolol%'
      OR match_txt LIKE '%carvedilol%'
      OR match_txt LIKE '%amlodipine%'
      OR match_txt LIKE '%lisinopril%'
      OR match_txt LIKE '%ramipril%'
      OR match_txt LIKE '%losartan%'
      OR match_txt LIKE '%valsartan%'
      OR match_txt LIKE '%atorvastatin%'
      OR match_txt LIKE '%rosuvastatin%'
      OR match_txt LIKE '%furosemide%'
      OR match_txt LIKE '%spironolactone%'
    THEN 1 ELSE 0 END) AS has_cardiovascular_drug,
  MAX(CASE
    WHEN match_txt LIKE '%aspirin%'
      OR match_txt LIKE '%acetylsalicylic%'
      OR match_txt LIKE '%clopidogrel%'
      OR match_txt LIKE '%prasugrel%'
      OR match_txt LIKE '%ticagrelor%'
    THEN 1 ELSE 0 END) AS has_antiplatelet,
  MAX(CASE
    WHEN match_txt LIKE '%ibuprofen%'
      OR match_txt LIKE '%naproxen%'
      OR match_txt LIKE '%diclofenac%'
      OR match_txt LIKE '%ketoprofen%'
      OR match_txt LIKE '%celecoxib%'
      OR match_txt LIKE '%meloxicam%'
    THEN 1 ELSE 0 END) AS has_nsaid,
  MAX(CASE
    WHEN match_txt LIKE '%sertraline%'
      OR match_txt LIKE '%fluoxetine%'
      OR match_txt LIKE '%paroxetine%'
      OR match_txt LIKE '%escitalopram%'
      OR match_txt LIKE '%citalopram%'
      OR match_txt LIKE '%venlafaxine%'
      OR match_txt LIKE '%duloxetine%'
      OR match_txt LIKE '%quetiapine%'
      OR match_txt LIKE '%olanzapine%'
      OR match_txt LIKE '%risperidone%'
      OR match_txt LIKE '%haloperidol%'
      OR match_txt LIKE '%lithium%'
    THEN 1 ELSE 0 END) AS has_psychiatric_drug,
  MAX(CASE
    WHEN match_txt LIKE '%diazepam%'
      OR match_txt LIKE '%alprazolam%'
      OR match_txt LIKE '%lorazepam%'
      OR match_txt LIKE '%clonazepam%'
      OR match_txt LIKE '%midazolam%'
      OR match_txt LIKE '%zolpidem%'
    THEN 1 ELSE 0 END) AS has_sedative_or_benzodiazepine,
  MAX(CASE
    WHEN match_txt LIKE '%vaccine%'
      OR match_txt LIKE '%moderna%'
      OR match_txt LIKE '%pfizer%'
      OR match_txt LIKE '%biontech%'
      OR match_txt LIKE '%comirnaty%'
      OR match_txt LIKE '%spikevax%'
      OR match_txt LIKE '%astrazeneca%'
      OR match_txt LIKE '%janssen%'
    THEN 1 ELSE 0 END) AS has_vaccine
FROM drug_row
GROUP BY primaryid;

CREATE OR REPLACE TEMP TABLE _reac_features AS
WITH reac_row AS (
  SELECT
    r.primaryid,
    r.pt,
    r.drug_rec_act,
    LOWER(TRIM(CAST(r.pt AS VARCHAR))) AS pt_l
  FROM reac_clean AS r
  INNER JOIN _case_universe AS u
    ON u.primaryid = r.primaryid
)
SELECT
  primaryid,
  COUNT(DISTINCT NULLIF(TRIM(CAST(pt AS VARCHAR)), '')) AS n_distinct_reactions,
  COUNT(DISTINCT NULLIF(TRIM(CAST(drug_rec_act AS VARCHAR)), '')) AS n_distinct_drug_rec_act,
  MAX(CASE
    WHEN pt_l LIKE '%respiratory%'
      OR pt_l LIKE '%dyspnea%'
      OR pt_l LIKE '%dyspnoea%'
      OR pt_l LIKE '%respiratory failure%'
      OR pt_l LIKE '%hypoxia%'
    THEN 1 ELSE 0 END) AS has_respiratory_symptoms,
  MAX(CASE
    WHEN pt_l LIKE '%arrhythmia%'
      OR pt_l LIKE '%cardiac%'
      OR pt_l LIKE '%myocardial%'
      OR pt_l LIKE '%heart%'
      OR pt_l LIKE '%tachycardia%'
      OR pt_l LIKE '%bradycardia%'
    THEN 1 ELSE 0 END) AS has_cardiovascular_symptoms,
  MAX(CASE
    WHEN pt_l LIKE '%hepatic%'
      OR pt_l LIKE '%liver%'
      OR pt_l LIKE '%hepatotoxicity%'
      OR pt_l LIKE '%hepatitis%'
    THEN 1 ELSE 0 END) AS has_hepatic_symptoms,
  MAX(CASE
    WHEN pt_l LIKE '%renal%'
      OR pt_l LIKE '%kidney%'
      OR pt_l LIKE '%acute kidney injury%'
      OR pt_l LIKE '%renal failure%'
    THEN 1 ELSE 0 END) AS has_renal_symptoms,
  MAX(CASE
    WHEN pt_l LIKE '%seizure%'
      OR pt_l LIKE '%stroke%'
      OR pt_l LIKE '%coma%'
      OR pt_l LIKE '%cerebrovascular%'
    THEN 1 ELSE 0 END) AS has_neurological_symptoms,
  MAX(CASE
    WHEN pt_l LIKE '%respiratory failure%'
      OR pt_l LIKE '%acute respiratory failure%'
      OR pt_l LIKE '%hypoxia%'
      OR pt_l LIKE '%dyspnoea%'
      OR pt_l LIKE '%dyspnea%'
      OR pt_l LIKE '%oxygen saturation decreased%'
      OR pt_l LIKE '%pulmonary oedema%'
      OR pt_l LIKE '%pulmonary edema%'
      OR pt_l LIKE '%pneumonia%'
      OR pt_l LIKE '%covid-19 pneumonia%'
    THEN 1 ELSE 0 END) AS has_respiratory_failure,
  MAX(CASE
    WHEN pt_l LIKE '%cardiac arrest%'
      OR pt_l LIKE '%cardiorespiratory arrest%'
      OR pt_l LIKE '%ventricular fibrillation%'
      OR pt_l LIKE '%ventricular tachycardia%'
      OR pt_l LIKE '%arrhythmia%'
      OR pt_l LIKE '%atrial fibrillation%'
      OR pt_l LIKE '%bradycardia%'
      OR pt_l LIKE '%tachycardia%'
    THEN 1 ELSE 0 END) AS has_cardiac_arrest_or_arrhythmia,
  MAX(CASE
    WHEN pt_l LIKE '%myocardial infarction%'
      OR pt_l LIKE '%acute myocardial infarction%'
      OR pt_l LIKE '%myocardial ischaemia%'
      OR pt_l LIKE '%myocardial ischemia%'
      OR pt_l LIKE '%cardiac failure%'
      OR pt_l LIKE '%congestive cardiac failure%'
    THEN 1 ELSE 0 END) AS has_myocardial_event,
  MAX(CASE
    WHEN pt_l LIKE '%thrombosis%'
      OR pt_l LIKE '%deep vein thrombosis%'
      OR pt_l LIKE '%pulmonary embolism%'
      OR pt_l LIKE '%embolism%'
      OR pt_l LIKE '%stroke%'
      OR pt_l LIKE '%cerebrovascular accident%'
      OR pt_l LIKE '%cerebral infarction%'
    THEN 1 ELSE 0 END) AS has_thrombotic_event,
  MAX(CASE
    WHEN pt_l LIKE '%haemorrhage%'
      OR pt_l LIKE '%hemorrhage%'
      OR pt_l LIKE '%gastrointestinal haemorrhage%'
      OR pt_l LIKE '%gastrointestinal hemorrhage%'
      OR pt_l LIKE '%cerebral haemorrhage%'
      OR pt_l LIKE '%cerebral hemorrhage%'
      OR pt_l LIKE '%bleeding%'
      OR pt_l LIKE '%epistaxis%'
      OR pt_l LIKE '%melaena%'
      OR pt_l LIKE '%melena%'
    THEN 1 ELSE 0 END) AS has_bleeding_event,
  MAX(CASE
    WHEN pt_l LIKE '%sepsis%'
      OR pt_l LIKE '%septic shock%'
      OR pt_l LIKE '%bacteraemia%'
      OR pt_l LIKE '%bacteremia%'
      OR pt_l LIKE '%infection%'
      OR pt_l LIKE '%pneumonia%'
      OR pt_l LIKE '%urinary tract infection%'
    THEN 1 ELSE 0 END) AS has_sepsis_or_infection,
  MAX(CASE
    WHEN pt_l LIKE '%anaphylactic reaction%'
      OR pt_l LIKE '%anaphylactic shock%'
      OR pt_l LIKE '%hypersensitivity%'
      OR pt_l LIKE '%angioedema%'
      OR pt_l LIKE '%urticaria%'
    THEN 1 ELSE 0 END) AS has_anaphylaxis_or_allergy,
  MAX(CASE
    WHEN pt_l LIKE '%acute kidney injury%'
      OR pt_l LIKE '%renal failure%'
      OR pt_l LIKE '%renal impairment%'
      OR pt_l LIKE '%kidney injury%'
    THEN 1 ELSE 0 END) AS has_renal_failure,
  MAX(CASE
    WHEN pt_l LIKE '%hepatic failure%'
      OR pt_l LIKE '%liver injury%'
      OR pt_l LIKE '%drug-induced liver injury%'
      OR pt_l LIKE '%hepatitis%'
      OR pt_l LIKE '%transaminases increased%'
      OR pt_l LIKE '%alanine aminotransferase increased%'
      OR pt_l LIKE '%aspartate aminotransferase increased%'
    THEN 1 ELSE 0 END) AS has_hepatic_failure,
  MAX(CASE
    WHEN pt_l LIKE '%coma%'
      OR pt_l LIKE '%seizure%'
      OR pt_l LIKE '%convulsion%'
      OR pt_l LIKE '%loss of consciousness%'
      OR pt_l LIKE '%encephalopathy%'
      OR pt_l LIKE '%cerebrovascular accident%'
    THEN 1 ELSE 0 END) AS has_neurological_serious,
  MAX(CASE
    WHEN pt_l LIKE '%gastrointestinal haemorrhage%'
      OR pt_l LIKE '%gastrointestinal hemorrhage%'
      OR pt_l LIKE '%pancreatitis%'
      OR pt_l LIKE '%intestinal perforation%'
      OR pt_l LIKE '%colitis%'
    THEN 1 ELSE 0 END) AS has_gastrointestinal_serious
FROM reac_row
GROUP BY primaryid;

CREATE OR REPLACE TEMP TABLE _indi_features AS
WITH indi_row AS (
  SELECT
    i.primaryid,
    i.indi_pt,
    LOWER(TRIM(CAST(i.indi_pt AS VARCHAR))) AS indi_l
  FROM indi_clean AS i
  INNER JOIN _case_universe AS u
    ON u.primaryid = i.primaryid
)
SELECT
  primaryid,
  COUNT(DISTINCT NULLIF(TRIM(CAST(indi_pt AS VARCHAR)), '')) AS n_distinct_indications,
  MAX(CASE
    WHEN indi_l LIKE '%cancer%'
      OR indi_l LIKE '%malignan%'
      OR indi_l LIKE '%tumor%'
      OR indi_l LIKE '%neoplasm%'
    THEN 1 ELSE 0 END) AS has_cancer_indication,
  MAX(CASE
    WHEN indi_l LIKE '%cardiac%'
      OR indi_l LIKE '%heart%'
      OR indi_l LIKE '%arrhythmia%'
      OR indi_l LIKE '%coronary%'
    THEN 1 ELSE 0 END) AS has_cardiac_indication,
  MAX(CASE
    WHEN indi_l LIKE '%renal%'
      OR indi_l LIKE '%kidney%'
    THEN 1 ELSE 0 END) AS has_renal_indication,
  MAX(CASE
    WHEN indi_l LIKE '%diabetes%'
      OR indi_l LIKE '%type 2 diabetes%'
      OR indi_l LIKE '%type ii diabetes%'
      OR indi_l LIKE '%diabetic%'
    THEN 1 ELSE 0 END) AS has_diabetes_indication,
  MAX(CASE
    WHEN indi_l LIKE '%immunosuppres%'
      OR indi_l LIKE '%hiv%'
      OR indi_l LIKE '%transplant%'
    THEN 1 ELSE 0 END) AS has_immunosuppression_indication,
  MAX(CASE
    WHEN indi_l LIKE '%cancer%'
      OR indi_l LIKE '%carcinoma%'
      OR indi_l LIKE '%malignancy%'
      OR indi_l LIKE '%malignant%'
      OR indi_l LIKE '%tumour%'
      OR indi_l LIKE '%tumor%'
      OR indi_l LIKE '%neoplasm%'
      OR indi_l LIKE '%lymphoma%'
      OR indi_l LIKE '%leukemia%'
      OR indi_l LIKE '%leukaemia%'
      OR indi_l LIKE '%myeloma%'
    THEN 1 ELSE 0 END) AS has_oncology_indication,
  MAX(CASE
    WHEN indi_l LIKE '%heart failure%'
      OR indi_l LIKE '%cardiac failure%'
      OR indi_l LIKE '%atrial fibrillation%'
      OR indi_l LIKE '%hypertension%'
      OR indi_l LIKE '%coronary artery disease%'
      OR indi_l LIKE '%myocardial infarction%'
      OR indi_l LIKE '%angina%'
      OR indi_l LIKE '%arrhythmia%'
    THEN 1 ELSE 0 END) AS has_cardiovascular_indication,
  MAX(CASE
    WHEN indi_l LIKE '%chronic kidney disease%'
      OR indi_l LIKE '%renal failure%'
      OR indi_l LIKE '%renal impairment%'
      OR indi_l LIKE '%kidney disease%'
      OR indi_l LIKE '%dialysis%'
    THEN 1 ELSE 0 END) AS has_chronic_kidney_disease_indication,
  MAX(CASE
    WHEN indi_l LIKE '%asthma%'
      OR indi_l LIKE '%copd%'
      OR indi_l LIKE '%chronic obstructive pulmonary disease%'
      OR indi_l LIKE '%pneumonia%'
      OR indi_l LIKE '%respiratory failure%'
      OR indi_l LIKE '%pulmonary disease%'
    THEN 1 ELSE 0 END) AS has_respiratory_indication,
  MAX(CASE
    WHEN indi_l LIKE '%infection%'
      OR indi_l LIKE '%bacterial infection%'
      OR indi_l LIKE '%viral infection%'
      OR indi_l LIKE '%covid-19%'
      OR indi_l LIKE '%covid 19%'
      OR indi_l LIKE '%pneumonia%'
      OR indi_l LIKE '%sepsis%'
      OR indi_l LIKE '%influenza%'
    THEN 1 ELSE 0 END) AS has_infection_indication,
  MAX(CASE
    WHEN indi_l LIKE '%rheumatoid arthritis%'
      OR indi_l LIKE '%psoriasis%'
      OR indi_l LIKE '%crohn%'
      OR indi_l LIKE '%ulcerative colitis%'
      OR indi_l LIKE '%lupus%'
      OR indi_l LIKE '%multiple sclerosis%'
      OR indi_l LIKE '%autoimmune%'
    THEN 1 ELSE 0 END) AS has_autoimmune_indication,
  MAX(CASE
    WHEN indi_l LIKE '%depression%'
      OR indi_l LIKE '%anxiety%'
      OR indi_l LIKE '%schizophrenia%'
      OR indi_l LIKE '%bipolar disorder%'
      OR indi_l LIKE '%psychosis%'
    THEN 1 ELSE 0 END) AS has_psychiatric_indication,
  MAX(CASE
    WHEN indi_l LIKE '%pain%'
      OR indi_l LIKE '%chronic pain%'
      OR indi_l LIKE '%back pain%'
      OR indi_l LIKE '%neuropathic pain%'
      OR indi_l LIKE '%migraine%'
    THEN 1 ELSE 0 END) AS has_pain_indication,
  MAX(CASE
    WHEN indi_l LIKE '%transplant%'
      OR indi_l LIKE '%renal transplant%'
      OR indi_l LIKE '%liver transplant%'
      OR indi_l LIKE '%graft rejection%'
    THEN 1 ELSE 0 END) AS has_transplant_indication
FROM indi_row
GROUP BY primaryid;

CREATE OR REPLACE TEMP TABLE _ther_features AS
WITH parsed AS (
  SELECT
    t.primaryid,
    COALESCE(
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.start_dt AS VARCHAR))) >= 8 THEN SUBSTR(TRIM(CAST(t.start_dt AS VARCHAR)), 1, 8) END, '%Y%m%d') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.start_dt AS VARCHAR))) >= 6 THEN SUBSTR(TRIM(CAST(t.start_dt AS VARCHAR)), 1, 6) END, '%Y%m') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.start_dt AS VARCHAR))) >= 4 THEN SUBSTR(TRIM(CAST(t.start_dt AS VARCHAR)), 1, 4) END, '%Y') AS DATE)
    ) AS start_date,
    COALESCE(
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.end_dt AS VARCHAR))) >= 8 THEN SUBSTR(TRIM(CAST(t.end_dt AS VARCHAR)), 1, 8) END, '%Y%m%d') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.end_dt AS VARCHAR))) >= 6 THEN SUBSTR(TRIM(CAST(t.end_dt AS VARCHAR)), 1, 6) END, '%Y%m') AS DATE),
      TRY_CAST(strptime(CASE WHEN LENGTH(TRIM(CAST(t.end_dt AS VARCHAR))) >= 4 THEN SUBSTR(TRIM(CAST(t.end_dt AS VARCHAR)), 1, 4) END, '%Y') AS DATE)
    ) AS end_date
  FROM ther_clean AS t
  INNER JOIN _case_universe AS u
    ON u.primaryid = t.primaryid
)
SELECT
  primaryid,
  COUNT(DISTINCT struct_pack(s := start_date, e := end_date)) AS n_distinct_therapies,
  MIN(start_date) AS min_start_dt,
  MAX(end_date) AS max_end_dt
FROM parsed
GROUP BY primaryid;

CREATE OR REPLACE TEMP TABLE _rpsr_features AS
SELECT
  r.primaryid,
  COUNT(DISTINCT NULLIF(TRIM(CAST(r.rpsr_cod AS VARCHAR)), '')) AS n_distinct_report_sources
FROM rpsr_clean AS r
INNER JOIN _case_universe AS u
  ON u.primaryid = r.primaryid
GROUP BY r.primaryid;

-- ==========================================================
-- 4) Final case-level wide table
-- ==========================================================
CREATE OR REPLACE TABLE ml_case_features AS
SELECT
  u.primaryid,
  COALESCE(t.outcome_death, 0) AS outcome_death,
  u.sex,
  u.occr_country,
  u.rept_cod,
  u.report_year,
  u.covid_phase,
  u.age_years,
  u.weight_kg,
  u.occp_cod,
  u.reporting_delay_days,
  u.fda_receipt_delay_days,
  COALESCE(dr.n_distinct_drugs, 0) AS n_distinct_drugs,
  COALESCE(dr.n_suspect_drugs, 0) AS n_suspect_drugs,
  COALESCE(dr.n_secondary_suspect_drugs, 0) AS n_secondary_suspect_drugs,
  COALESCE(dr.n_concomitant_drugs, 0) AS n_concomitant_drugs,
  COALESCE(dr.n_interacting_drugs, 0) AS n_interacting_drugs,
  CASE WHEN COALESCE(dr.n_distinct_drugs, 0) >= 5 THEN 1 ELSE 0 END AS polypharmacy_5plus,
  CASE WHEN COALESCE(dr.n_distinct_drugs, 0) >= 10 THEN 1 ELSE 0 END AS polypharmacy_10plus,
  CASE
    WHEN COALESCE(dr.n_distinct_drugs, 0) >= 3 AND COALESCE(dr.n_interacting_drugs, 0) >= 2 THEN 1
    ELSE 0
  END AS polypharmacy_with_interactions,
  COALESCE(dr.n_routes, 0) AS n_routes,
  COALESCE(dr.has_oral_route, 0) AS has_oral_route,
  COALESCE(dr.has_iv_route, 0) AS has_iv_route,
  COALESCE(dr.has_intramuscular_route, 0) AS has_intramuscular_route,
  COALESCE(dr.has_subcutaneous_route, 0) AS has_subcutaneous_route,
  CASE
    WHEN COALESCE(dr.has_iv_route, 0) = 1
      OR COALESCE(dr.has_intramuscular_route, 0) = 1
      OR COALESCE(dr.has_subcutaneous_route, 0) = 1
    THEN 1 ELSE 0
  END AS has_invasive_route,
  CASE
    WHEN COALESCE(dr.has_iv_route, 0) = 1 AND COALESCE(dr.n_concomitant_drugs, 0) >= 3 THEN 1
    ELSE 0
  END AS iv_with_polypharmacy,
  COALESCE(dr.has_opioid, 0) AS has_opioid,
  COALESCE(dr.has_anticoagulant, 0) AS has_anticoagulant,
  COALESCE(dr.has_chemotherapy, 0) AS has_chemotherapy,
  COALESCE(dr.has_antibiotic, 0) AS has_antibiotic,
  COALESCE(dr.has_antiviral, 0) AS has_antiviral,
  COALESCE(dr.has_corticosteroid, 0) AS has_corticosteroid,
  COALESCE(dr.has_immunomodulator, 0) AS has_immunomodulator,
  COALESCE(dr.has_antineoplastic, 0) AS has_antineoplastic,
  COALESCE(dr.has_diabetes_drug, 0) AS has_diabetes_drug,
  COALESCE(dr.has_cardiovascular_drug, 0) AS has_cardiovascular_drug,
  COALESCE(dr.has_antiplatelet, 0) AS has_antiplatelet,
  COALESCE(dr.has_nsaid, 0) AS has_nsaid,
  COALESCE(dr.has_psychiatric_drug, 0) AS has_psychiatric_drug,
  COALESCE(dr.has_sedative_or_benzodiazepine, 0) AS has_sedative_or_benzodiazepine,
  COALESCE(dr.has_vaccine, 0) AS has_vaccine,
  COALESCE(dr.has_dose_amt, 0) AS has_dose_amt,
  COALESCE(dr.has_dose_amt, 0) AS has_dose_info,
  dr.max_dose_amt,
  CASE WHEN dr.max_dose_amt IS NOT NULL AND dr.max_dose_amt > 1000 THEN 1 ELSE 0 END AS has_high_dose,
  COALESCE(dr.n_distinct_dose_units, 0) AS n_distinct_dose_units,
  COALESCE(dr.n_distinct_dose_units, 0) AS n_dose_unit_variations,
  COALESCE(rc.n_distinct_reactions, 0) AS n_distinct_reactions,
  CASE WHEN COALESCE(rc.n_distinct_reactions, 0) >= 3 THEN 1 ELSE 0 END AS has_multiple_reactions,
  CASE WHEN COALESCE(rc.n_distinct_reactions, 0) >= 5 THEN 1 ELSE 0 END AS has_many_reactions,
  COALESCE(rc.n_distinct_drug_rec_act, 0) AS n_distinct_drug_rec_act,
  COALESCE(rc.has_respiratory_symptoms, 0) AS has_respiratory_symptoms,
  COALESCE(rc.has_cardiovascular_symptoms, 0) AS has_cardiovascular_symptoms,
  COALESCE(rc.has_hepatic_symptoms, 0) AS has_hepatic_symptoms,
  COALESCE(rc.has_renal_symptoms, 0) AS has_renal_symptoms,
  COALESCE(rc.has_neurological_symptoms, 0) AS has_neurological_symptoms,
  COALESCE(rc.has_respiratory_failure, 0) AS has_respiratory_failure,
  COALESCE(rc.has_cardiac_arrest_or_arrhythmia, 0) AS has_cardiac_arrest_or_arrhythmia,
  COALESCE(rc.has_myocardial_event, 0) AS has_myocardial_event,
  COALESCE(rc.has_thrombotic_event, 0) AS has_thrombotic_event,
  COALESCE(rc.has_bleeding_event, 0) AS has_bleeding_event,
  COALESCE(rc.has_sepsis_or_infection, 0) AS has_sepsis_or_infection,
  COALESCE(rc.has_anaphylaxis_or_allergy, 0) AS has_anaphylaxis_or_allergy,
  COALESCE(rc.has_renal_failure, 0) AS has_renal_failure,
  COALESCE(rc.has_hepatic_failure, 0) AS has_hepatic_failure,
  COALESCE(rc.has_neurological_serious, 0) AS has_neurological_serious,
  COALESCE(rc.has_gastrointestinal_serious, 0) AS has_gastrointestinal_serious,
  COALESCE(i.n_distinct_indications, 0) AS n_distinct_indications,
  COALESCE(i.has_cancer_indication, 0) AS has_cancer_indication,
  COALESCE(i.has_cardiac_indication, 0) AS has_cardiac_indication,
  COALESCE(i.has_renal_indication, 0) AS has_renal_indication,
  COALESCE(i.has_diabetes_indication, 0) AS has_diabetes_indication,
  COALESCE(i.has_immunosuppression_indication, 0) AS has_immunosuppression_indication,
  COALESCE(i.has_oncology_indication, 0) AS has_oncology_indication,
  COALESCE(i.has_cardiovascular_indication, 0) AS has_cardiovascular_indication,
  COALESCE(i.has_chronic_kidney_disease_indication, 0) AS has_chronic_kidney_disease_indication,
  COALESCE(i.has_respiratory_indication, 0) AS has_respiratory_indication,
  COALESCE(i.has_infection_indication, 0) AS has_infection_indication,
  COALESCE(i.has_autoimmune_indication, 0) AS has_autoimmune_indication,
  COALESCE(i.has_psychiatric_indication, 0) AS has_psychiatric_indication,
  COALESCE(i.has_pain_indication, 0) AS has_pain_indication,
  COALESCE(i.has_transplant_indication, 0) AS has_transplant_indication,
  COALESCE(th.n_distinct_therapies, 0) AS n_distinct_therapies,
  th.min_start_dt,
  th.max_end_dt,
  date_diff('day', th.min_start_dt, th.max_end_dt) AS treatment_duration_days,
  CASE WHEN date_diff('day', th.min_start_dt, th.max_end_dt) > 90 THEN 1 ELSE 0 END AS has_long_therapy,
  COALESCE(rs.n_distinct_report_sources, 0) AS n_distinct_report_sources
FROM _case_universe AS u
LEFT JOIN _target AS t
  ON t.primaryid = u.primaryid
LEFT JOIN _drug_features AS dr
  ON dr.primaryid = u.primaryid
LEFT JOIN _reac_features AS rc
  ON rc.primaryid = u.primaryid
LEFT JOIN _indi_features AS i
  ON i.primaryid = u.primaryid
LEFT JOIN _ther_features AS th
  ON th.primaryid = u.primaryid
LEFT JOIN _rpsr_features AS rs
  ON rs.primaryid = u.primaryid;
