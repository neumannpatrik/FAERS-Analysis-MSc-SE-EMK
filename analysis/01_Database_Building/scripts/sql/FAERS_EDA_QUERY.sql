USE faers;

-- ==========================================================
-- DuckDB low-memory settings
-- ==========================================================
SET threads = 2;
SET preserve_insertion_order = false;
-- If needed, increase this manually (example: '2GB', '4GB')
SET memory_limit = '4GB';

-- ==========================================================
-- COVID Focus Drug ATC Pipeline (DuckDB, temp tables)
-- PS already filtered in clean views.
-- ==========================================================

-- STEP 1: Base dataset + focus flag
DROP TABLE IF EXISTS tmp_drug_base;
CREATE TEMP TABLE tmp_drug_base AS
SELECT DISTINCT
    d.primaryid,
    d.caseid,
    d.drug_seq,
    d.role_cod,
    d.drugname,
    d.prod_ai,
    CASE
        WHEN m.prod_ai_key IS NOT NULL THEN 1
        ELSE 0
    END AS is_focus_drug,
    m.atc_code,
    m.atc_group_l1,
    m.atc_group_l2,
    m.atc_group_l3,
    m.atc_group_l4,
    -- received_date: fda_dt parse from demo_clean (analysis date anchor)
    COALESCE(
        TRY_CAST(dc.fda_dt AS DATE),
        TRY_CAST(strptime(
            CASE
                WHEN LENGTH(TRIM(CAST(dc.fda_dt AS VARCHAR))) >= 8
                    THEN SUBSTR(TRIM(CAST(dc.fda_dt AS VARCHAR)), 1, 8)
                ELSE NULL
            END,
            '%Y%m%d'
        ) AS DATE)
    ) AS received_date,
    TRY_CAST(dc.age AS DOUBLE) AS age_num,
    CASE
        WHEN dc.sex IS NULL THEN 'N/A'
        WHEN UPPER(TRIM(CAST(dc.sex AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE TRIM(CAST(dc.sex AS VARCHAR))
    END AS sex,
    CASE
        WHEN dc.rept_cod IS NULL THEN 'N/A'
        WHEN UPPER(TRIM(CAST(dc.rept_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE TRIM(CAST(dc.rept_cod AS VARCHAR))
    END AS reporter_type,
    CASE
        WHEN dc.reporter_country IS NULL THEN 'N/A'
        WHEN UPPER(TRIM(CAST(dc.reporter_country AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE TRIM(CAST(dc.reporter_country AS VARCHAR))
    END AS reporter_country,
    CASE
        WHEN dc.occr_country IS NULL THEN 'N/A'
        WHEN UPPER(TRIM(CAST(dc.occr_country AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE TRIM(CAST(dc.occr_country AS VARCHAR))
    END AS occr_country
FROM drug_clean AS d
LEFT JOIN dim_focus_drug_atc AS m
    ON LOWER(d.prod_ai) = m.prod_ai_key
LEFT JOIN demo_clean AS dc
    ON dc.primaryid = d.primaryid;

DROP TABLE IF EXISTS tmp_case_period;
CREATE TEMP TABLE tmp_case_period AS
SELECT
    primaryid,
    received_date,
    CASE
        WHEN received_date BETWEEN DATE '2019-09-11' AND DATE '2020-03-10'
            THEN 'Pandémia előtti időszak'
        WHEN received_date BETWEEN DATE '2020-03-11' AND DATE '2020-09-10'
            THEN 'Első félév (WHO járványnak nyilvánítás)'
        WHEN received_date BETWEEN DATE '2020-09-11' AND DATE '2021-03-10'
            THEN 'Második félév'
        ELSE NULL
    END AS covid_period
FROM (
    SELECT DISTINCT
        primaryid,
        received_date
    FROM tmp_drug_base
) x;

DROP TABLE IF EXISTS tmp_case_flags;
CREATE TEMP TABLE tmp_case_flags AS
SELECT
    b.primaryid,
    cp.received_date,
    cp.covid_period,
    MAX(b.is_focus_drug) AS is_focus_case
FROM tmp_drug_base b
LEFT JOIN tmp_case_period cp
    ON cp.primaryid = b.primaryid
GROUP BY b.primaryid, cp.received_date, cp.covid_period;

-- STEP 3: Daily / Monthly aggregations
DROP TABLE IF EXISTS tmp_daily_counts;
CREATE TEMP TABLE tmp_daily_counts AS
SELECT
    received_date AS day_date,
    covid_period,
    COUNT(DISTINCT primaryid) AS total_reports,
    COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_reports,
    100.0 * COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END)
        / NULLIF(COUNT(DISTINCT primaryid), 0) AS focus_proportion_pct
FROM tmp_case_flags
WHERE received_date IS NOT NULL
  AND covid_period IS NOT NULL
GROUP BY received_date, covid_period;

DROP TABLE IF EXISTS tmp_period_counts;
CREATE TEMP TABLE tmp_period_counts AS
SELECT
    covid_period,
    COUNT(DISTINCT primaryid) AS total_reports,
    COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_reports,
    100.0 * COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END)
        / NULLIF(COUNT(DISTINCT primaryid), 0) AS focus_proportion_pct
FROM tmp_case_flags
WHERE received_date IS NOT NULL
  AND covid_period IS NOT NULL
GROUP BY 1;

-- STEP 4 + STEP 8: RRF and ATC level metrics (primary = ATC L1)
DROP TABLE IF EXISTS tmp_focus_case_atc_l1;
CREATE TEMP TABLE tmp_focus_case_atc_l1 AS
SELECT DISTINCT
    b.primaryid,
    cp.covid_period,
    COALESCE(b.atc_group_l1, 'N/A') AS atc_group_l1
FROM tmp_drug_base b
JOIN tmp_case_period cp
    ON cp.primaryid = b.primaryid
WHERE b.is_focus_drug = 1
  AND cp.received_date IS NOT NULL
  AND cp.covid_period IS NOT NULL;

DROP TABLE IF EXISTS tmp_rrf_atc_l1_period;
CREATE TEMP TABLE tmp_rrf_atc_l1_period AS
WITH total_by_period AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_reports
    FROM (
        SELECT DISTINCT
            primaryid,
            covid_period
        FROM tmp_case_flags
        WHERE received_date IS NOT NULL
          AND covid_period IS NOT NULL
    ) t
    GROUP BY 1
),
atc_by_period AS (
    SELECT
        covid_period,
        atc_group_l1,
        COUNT(DISTINCT primaryid) AS atc_group_reports
    FROM tmp_focus_case_atc_l1
    GROUP BY 1, 2
)
SELECT
    a.covid_period,
    a.atc_group_l1,
    a.atc_group_reports,
    t.total_reports,
    1.0 * a.atc_group_reports / NULLIF(t.total_reports, 0) AS rrf
FROM atc_by_period a
JOIN total_by_period t
    ON t.covid_period = a.covid_period;

DROP TABLE IF EXISTS tmp_atc_level_metrics_period;
CREATE TEMP TABLE tmp_atc_level_metrics_period AS
SELECT
    m.covid_period,
    'FULL_FOCUS_GROUP' AS level_name,
    'ALL' AS level_value,
    m.focus_reports AS reports,
    m.total_reports,
    1.0 * m.focus_reports / NULLIF(m.total_reports, 0) AS proportion,
    1.0 * m.focus_reports / NULLIF(m.total_reports, 0) AS rrf
FROM tmp_period_counts m

UNION ALL

SELECT
    r.covid_period,
    'ATC_L1' AS level_name,
    r.atc_group_l1 AS level_value,
    r.atc_group_reports AS reports,
    r.total_reports,
    1.0 * r.atc_group_reports / NULLIF(r.total_reports, 0) AS proportion,
    r.rrf
FROM tmp_rrf_atc_l1_period r;

-- STEP 5: Numerical variables (focus only)
DROP TABLE IF EXISTS tmp_focus_case_demo;
CREATE TEMP TABLE tmp_focus_case_demo AS
SELECT DISTINCT
    cf.primaryid,
    cf.received_date,
    cf.covid_period,
    b.age_num
FROM tmp_case_flags cf
LEFT JOIN (
    SELECT DISTINCT primaryid, age_num
    FROM tmp_drug_base
) b
    ON b.primaryid = cf.primaryid
WHERE cf.is_focus_case = 1
  AND cf.received_date IS NOT NULL
  AND cf.covid_period IS NOT NULL;

DROP TABLE IF EXISTS tmp_focus_daily_counts;
CREATE TEMP TABLE tmp_focus_daily_counts AS
SELECT
    received_date,
    covid_period,
    COUNT(DISTINCT primaryid) AS daily_focus_reports
FROM tmp_focus_case_demo
GROUP BY received_date, covid_period;

DROP TABLE IF EXISTS tmp_total_daily_counts;
CREATE TEMP TABLE tmp_total_daily_counts AS
SELECT
    received_date,
    covid_period,
    COUNT(DISTINCT primaryid) AS daily_total_reports
FROM tmp_case_flags
WHERE received_date IS NOT NULL
  AND covid_period IS NOT NULL
GROUP BY received_date, covid_period;

DROP TABLE IF EXISTS tmp_focus_numeric_period;
CREATE TEMP TABLE tmp_focus_numeric_period AS
WITH age_stats AS (
    SELECT
        covid_period,
        COUNT(age_num) AS n_age,
        quantile_cont(age_num, 0.5) AS median_age,
        quantile_cont(age_num, 0.25) AS age_q1,
        quantile_cont(age_num, 0.75) AS age_q3
    FROM tmp_focus_case_demo
    WHERE age_num IS NOT NULL
    GROUP BY covid_period
),
daily_stats AS (
    SELECT
        covid_period,
        AVG(daily_focus_reports) AS avg_daily_focus_reports,
        quantile_cont(daily_focus_reports, 0.5) AS median_daily_focus_reports,
        quantile_cont(daily_focus_reports, 0.25) AS daily_focus_reports_q1,
        quantile_cont(daily_focus_reports, 0.75) AS daily_focus_reports_q3
    FROM tmp_focus_daily_counts
    GROUP BY covid_period
),
total_daily_stats AS (
    SELECT
        covid_period,
        AVG(daily_total_reports) AS avg_daily_total_reports,
        quantile_cont(daily_total_reports, 0.5) AS median_daily_total_reports,
        quantile_cont(daily_total_reports, 0.25) AS daily_total_reports_q1,
        quantile_cont(daily_total_reports, 0.75) AS daily_total_reports_q3
    FROM tmp_total_daily_counts
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.n_age,
    a.median_age,
    a.age_q1,
    a.age_q3,
    d.avg_daily_focus_reports,
    d.median_daily_focus_reports,
    d.daily_focus_reports_q1,
    d.daily_focus_reports_q3,
    t.median_daily_total_reports AS median_daily_nonfocus_reports,
    t.daily_total_reports_q1 AS daily_nonfocus_reports_q1,
    t.daily_total_reports_q3 AS daily_nonfocus_reports_q3,
    t.avg_daily_total_reports,
    t.median_daily_total_reports,
    t.daily_total_reports_q1,
    t.daily_total_reports_q3
FROM age_stats a
LEFT JOIN daily_stats d
    ON d.covid_period = a.covid_period
LEFT JOIN total_daily_stats t
    ON t.covid_period = a.covid_period;

-- STEP 6: Categorical distributions (nem + fókusz; szex csak F / M / N/A)
DROP TABLE IF EXISTS tmp_focus_sex_distribution;
CREATE TEMP TABLE tmp_focus_sex_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN UPPER(TRIM(CAST(db.sex AS VARCHAR))) IN ('F', 'M') THEN UPPER(TRIM(CAST(db.sex AS VARCHAR)))
            ELSE 'N/A'
        END AS sex_code
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, sex
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        sex_code,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, sex_code
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.sex_code,
    COALESCE(lh.label_hu, CASE a.sex_code WHEN 'F' THEN 'Nő' WHEN 'M' THEN 'Férfi' ELSE 'Nincs adat / ismeretlen' END) AS sex_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'sex'
    AND lh.code = a.sex_code;

-- Bejelentés típus (demo.rept_cod) + magyar címke
DROP TABLE IF EXISTS tmp_focus_rept_cod_distribution;
CREATE TEMP TABLE tmp_focus_rept_cod_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN dc.rept_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.rept_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.rept_cod AS VARCHAR)))
        END AS rept_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, rept_cod
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        rept_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, rept_cod
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.rept_cod AS rept_cod,
    COALESCE(lh.label_hu, a.rept_cod) AS rept_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'rept_cod'
    AND lh.code = a.rept_cod;

DROP TABLE IF EXISTS tmp_focus_country_distribution;
CREATE TEMP TABLE tmp_focus_country_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN db.reporter_country IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(db.reporter_country AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE TRIM(CAST(db.reporter_country AS VARCHAR))
        END AS reporter_country
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, reporter_country
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        reporter_country,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, reporter_country
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.reporter_country,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period;

-- Jelentés típus (i_f_code), foglalkozás, korcsoport (demo)
DROP TABLE IF EXISTS tmp_focus_if_code_distribution;
CREATE TEMP TABLE tmp_focus_if_code_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN dc.i_f_code IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.i_f_code AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.i_f_code AS VARCHAR)))
        END AS i_f_code
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, i_f_code
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        i_f_code,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, i_f_code
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.i_f_code,
    COALESCE(lh.label_hu, a.i_f_code) AS i_f_code_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'i_f_code'
    AND lh.code = a.i_f_code;

DROP TABLE IF EXISTS tmp_focus_occp_cod_distribution;
CREATE TEMP TABLE tmp_focus_occp_cod_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN dc.occp_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.occp_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.occp_cod AS VARCHAR)))
        END AS occp_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, occp_cod
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        occp_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, occp_cod
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.occp_cod,
    COALESCE(lh.label_hu, a.occp_cod) AS occp_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'occp_cod'
    AND lh.code = a.occp_cod;

DROP TABLE IF EXISTS tmp_focus_age_grp_distribution;
CREATE TEMP TABLE tmp_focus_age_grp_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN dc.age_grp IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.age_grp AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.age_grp AS VARCHAR)))
        END AS age_grp
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, age_grp
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        age_grp,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, age_grp
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.age_grp,
    COALESCE(lh.label_hu, a.age_grp) AS age_grp_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'age_grp'
    AND lh.code = a.age_grp;

-- Szerep a szerhez (drug_clean = PS szűrt nézet; tipikusan egy kategória)
DROP TABLE IF EXISTS tmp_focus_role_cod_distribution;
CREATE TEMP TABLE tmp_focus_role_cod_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        CASE
            WHEN db.role_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(db.role_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(db.role_cod AS VARCHAR)))
        END AS role_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, role_cod
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        role_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, role_cod
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.role_cod,
    COALESCE(lh.label_hu, a.role_cod) AS role_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'role_cod'
    AND lh.code = a.role_cod;

-- Egy eset = egy outcome (FAERS-ben több outc sor lehet); súlyossági rang szerinti elsődleges kimenetel
DROP TABLE IF EXISTS tmp_case_best_outcome;
CREATE TEMP TABLE tmp_case_best_outcome AS
WITH outcome_ranked AS (
    SELECT
        o.primaryid,
        UPPER(TRIM(CAST(o.outc_cod AS VARCHAR))) AS outc_cod_norm,
        CASE UPPER(TRIM(CAST(o.outc_cod AS VARCHAR)))
            WHEN 'DE' THEN 1
            WHEN 'LT' THEN 2
            WHEN 'HO' THEN 3
            WHEN 'DS' THEN 4
            WHEN 'CA' THEN 5
            WHEN 'RI' THEN 6
            WHEN 'OT' THEN 7
            ELSE 8
        END AS seriousness_rank,
        CASE o.outc_cod
            WHEN 'DE' THEN 'Halál'
            WHEN 'LT' THEN 'Életveszélyes állapot'
            WHEN 'HO' THEN 'Kórházi kezelés (új felvétel vagy meghosszabbított bentfekvés)'
            WHEN 'DS' THEN 'Maradandó károsodás / rokkantság'
            WHEN 'CA' THEN 'Veleszületett rendellenesség'
            WHEN 'RI' THEN 'Beavatkozást igényelt maradandó károsodás megelőzése érdekében'
            WHEN 'OT' THEN 'Egyéb súlyos (orvosilag jelentős esemény)'
            ELSE 'N/A'
        END AS outcome_raw
    FROM outc_clean o
),
picked AS (
    SELECT
        primaryid,
        outc_cod_norm,
        outcome_raw
    FROM outcome_ranked
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY primaryid
        ORDER BY seriousness_rank ASC, outcome_raw ASC
    ) = 1
)
SELECT
    primaryid,
    CASE
        WHEN outc_cod_norm IS NULL
            OR UPPER(TRIM(CAST(outc_cod_norm AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE outc_cod_norm
    END AS best_outc_cod,
    CASE
        WHEN outcome_raw IS NULL THEN 'N/A'
        WHEN UPPER(TRIM(CAST(outcome_raw AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
        ELSE TRIM(CAST(outcome_raw AS VARCHAR))
    END AS best_outcome
FROM picked;

DROP TABLE IF EXISTS tmp_focus_outcome_distribution;
CREATE TEMP TABLE tmp_focus_outcome_distribution AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.covid_period,
        cf.is_focus_case,
        COALESCE(bo.best_outc_cod, 'N/A') AS outc_cod
    FROM tmp_case_flags cf
    LEFT JOIN tmp_case_best_outcome bo
        ON bo.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        covid_period,
        outc_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY covid_period, outc_cod
),
den AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
    GROUP BY covid_period
)
SELECT
    a.covid_period,
    a.outc_cod,
    COALESCE(lh.label_hu, a.outc_cod) AS outcome_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
JOIN den d
    ON d.covid_period = a.covid_period
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'outc_cod'
    AND lh.code = a.outc_cod;

-- STEP 7: Trend analysis datasets (regression-ready, by covid_period)
DROP TABLE IF EXISTS tmp_trend_period_focus_reports;
CREATE TEMP TABLE tmp_trend_period_focus_reports AS
SELECT
    CASE covid_period
        WHEN 'Pandémia előtti időszak' THEN 1
        WHEN 'Első félév (WHO járványnak nyilvánítás)' THEN 2
        WHEN 'Második félév' THEN 3
        ELSE NULL
    END AS time_index,
    focus_reports AS metric_value,
    covid_period
FROM tmp_period_counts;

DROP TABLE IF EXISTS tmp_trend_period_rrf_focus;
CREATE TEMP TABLE tmp_trend_period_rrf_focus AS
SELECT
    CASE covid_period
        WHEN 'Pandémia előtti időszak' THEN 1
        WHEN 'Első félév (WHO járványnak nyilvánítás)' THEN 2
        WHEN 'Második félév' THEN 3
        ELSE NULL
    END AS time_index,
    1.0 * focus_reports / NULLIF(total_reports, 0) AS metric_value,
    covid_period
FROM tmp_period_counts;

-- BONUS: period summary table
DROP TABLE IF EXISTS tmp_bonus_summary_period;
CREATE TEMP TABLE tmp_bonus_summary_period AS
WITH report_counts AS (
    SELECT
        covid_period,
        COUNT(DISTINCT primaryid) AS total_reports,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_reports
    FROM tmp_case_flags
    WHERE covid_period IS NOT NULL
    GROUP BY covid_period
),
age_stats AS (
    SELECT
        covid_period,
        AVG(age_num) AS avg_age,
        quantile_cont(age_num, 0.25) AS age_q1,
        quantile_cont(age_num, 0.75) AS age_q3
    FROM tmp_focus_case_demo
    WHERE age_num IS NOT NULL
    GROUP BY covid_period
)
SELECT
    r.covid_period,
    r.total_reports,
    r.focus_reports,
    100.0 * r.focus_reports / NULLIF(r.total_reports, 0) AS proportion_pct,
    a.avg_age,
    a.age_q1,
    a.age_q3
FROM report_counts r
LEFT JOIN age_stats a
    ON a.covid_period = r.covid_period;

-- Összevont időablak: a három pandémiai félév együtt (egy sor / egy kohorsz a szakdolgozathoz)
DROP TABLE IF EXISTS tmp_period_counts_combined;
CREATE TEMP TABLE tmp_period_counts_combined AS
SELECT
    'Összes elemzett időszak' AS covid_period,
    COUNT(DISTINCT primaryid) AS total_reports,
    COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_reports,
    100.0 * COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END)
        / NULLIF(COUNT(DISTINCT primaryid), 0) AS focus_proportion_pct
FROM tmp_case_flags
WHERE received_date IS NOT NULL
  AND covid_period IS NOT NULL;

DROP TABLE IF EXISTS tmp_focus_numeric_combined;
CREATE TEMP TABLE tmp_focus_numeric_combined AS
WITH age_stats AS (
    SELECT
        COUNT(age_num) AS n_age,
        quantile_cont(age_num, 0.5) AS median_age,
        quantile_cont(age_num, 0.25) AS age_q1,
        quantile_cont(age_num, 0.75) AS age_q3
    FROM tmp_focus_case_demo
    WHERE age_num IS NOT NULL
),
daily_stats AS (
    SELECT
        AVG(daily_focus_reports) AS avg_daily_focus_reports,
        quantile_cont(daily_focus_reports, 0.5) AS median_daily_focus_reports,
        quantile_cont(daily_focus_reports, 0.25) AS daily_focus_reports_q1,
        quantile_cont(daily_focus_reports, 0.75) AS daily_focus_reports_q3
    FROM tmp_focus_daily_counts
),
total_daily_stats AS (
    SELECT
        AVG(daily_total_reports) AS avg_daily_total_reports,
        quantile_cont(daily_total_reports, 0.5) AS median_daily_total_reports,
        quantile_cont(daily_total_reports, 0.25) AS daily_total_reports_q1,
        quantile_cont(daily_total_reports, 0.75) AS daily_total_reports_q3
    FROM tmp_total_daily_counts
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.n_age,
    a.median_age,
    a.age_q1,
    a.age_q3,
    d.avg_daily_focus_reports,
    d.median_daily_focus_reports,
    d.daily_focus_reports_q1,
    d.daily_focus_reports_q3,
    t.median_daily_total_reports AS median_daily_nonfocus_reports,
    t.daily_total_reports_q1 AS daily_nonfocus_reports_q1,
    t.daily_total_reports_q3 AS daily_nonfocus_reports_q3,
    t.avg_daily_total_reports,
    t.median_daily_total_reports,
    t.daily_total_reports_q1,
    t.daily_total_reports_q3
FROM age_stats a
CROSS JOIN daily_stats d
CROSS JOIN total_daily_stats t;

DROP TABLE IF EXISTS tmp_rrf_atc_l1_combined;
CREATE TEMP TABLE tmp_rrf_atc_l1_combined AS
WITH total_all AS (
    SELECT COUNT(DISTINCT primaryid) AS total_reports
    FROM tmp_case_flags
    WHERE received_date IS NOT NULL
      AND covid_period IS NOT NULL
),
atc_all AS (
    SELECT
        atc_group_l1,
        COUNT(DISTINCT primaryid) AS atc_group_reports
    FROM tmp_focus_case_atc_l1
    GROUP BY 1
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.atc_group_l1,
    a.atc_group_reports,
    t.total_reports,
    1.0 * a.atc_group_reports / NULLIF(t.total_reports, 0) AS rrf
FROM atc_all a
CROSS JOIN total_all t;

DROP TABLE IF EXISTS tmp_focus_sex_distribution_combined;
CREATE TEMP TABLE tmp_focus_sex_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN UPPER(TRIM(CAST(db.sex AS VARCHAR))) IN ('F', 'M') THEN UPPER(TRIM(CAST(db.sex AS VARCHAR)))
            ELSE 'N/A'
        END AS sex_code
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, sex
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        sex_code,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY sex_code
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.sex_code,
    COALESCE(lh.label_hu, CASE a.sex_code WHEN 'F' THEN 'Nő' WHEN 'M' THEN 'Férfi' ELSE 'Nincs adat / ismeretlen' END) AS sex_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'sex'
    AND lh.code = a.sex_code;

DROP TABLE IF EXISTS tmp_focus_rept_cod_distribution_combined;
CREATE TEMP TABLE tmp_focus_rept_cod_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN dc.rept_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.rept_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.rept_cod AS VARCHAR)))
        END AS rept_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, rept_cod
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        rept_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY rept_cod
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.rept_cod,
    COALESCE(lh.label_hu, a.rept_cod) AS rept_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'rept_cod'
    AND lh.code = a.rept_cod;

DROP TABLE IF EXISTS tmp_focus_country_distribution_combined;
CREATE TEMP TABLE tmp_focus_country_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN db.reporter_country IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(db.reporter_country AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE TRIM(CAST(db.reporter_country AS VARCHAR))
        END AS reporter_country
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, reporter_country
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        reporter_country,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY reporter_country
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.reporter_country,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d;

DROP TABLE IF EXISTS tmp_focus_outcome_distribution_combined;
CREATE TEMP TABLE tmp_focus_outcome_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        COALESCE(bo.best_outc_cod, 'N/A') AS outc_cod
    FROM tmp_case_flags cf
    LEFT JOIN tmp_case_best_outcome bo
        ON bo.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        outc_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY outc_cod
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.outc_cod,
    COALESCE(lh.label_hu, a.outc_cod) AS outcome_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'outc_cod'
    AND lh.code = a.outc_cod;

DROP TABLE IF EXISTS tmp_focus_if_code_distribution_combined;
CREATE TEMP TABLE tmp_focus_if_code_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN dc.i_f_code IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.i_f_code AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.i_f_code AS VARCHAR)))
        END AS i_f_code
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, i_f_code
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        i_f_code,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY i_f_code
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.i_f_code,
    COALESCE(lh.label_hu, a.i_f_code) AS i_f_code_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'i_f_code'
    AND lh.code = a.i_f_code;

DROP TABLE IF EXISTS tmp_focus_occp_cod_distribution_combined;
CREATE TEMP TABLE tmp_focus_occp_cod_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN dc.occp_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.occp_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.occp_cod AS VARCHAR)))
        END AS occp_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, occp_cod
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        occp_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY occp_cod
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.occp_cod,
    COALESCE(lh.label_hu, a.occp_cod) AS occp_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'occp_cod'
    AND lh.code = a.occp_cod;

DROP TABLE IF EXISTS tmp_focus_age_grp_distribution_combined;
CREATE TEMP TABLE tmp_focus_age_grp_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN dc.age_grp IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(dc.age_grp AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(dc.age_grp AS VARCHAR)))
        END AS age_grp
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, age_grp
        FROM demo_clean
    ) dc
        ON dc.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        age_grp,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY age_grp
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.age_grp,
    COALESCE(lh.label_hu, a.age_grp) AS age_grp_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'age_grp'
    AND lh.code = a.age_grp;

DROP TABLE IF EXISTS tmp_focus_role_cod_distribution_combined;
CREATE TEMP TABLE tmp_focus_role_cod_distribution_combined AS
WITH base AS (
    SELECT DISTINCT
        cf.primaryid,
        cf.is_focus_case,
        CASE
            WHEN db.role_cod IS NULL THEN 'N/A'
            WHEN UPPER(TRIM(CAST(db.role_cod AS VARCHAR))) IN ('', 'UNK', 'UNKNOWN', 'N/A', 'NA', 'NULL') THEN 'N/A'
            ELSE UPPER(TRIM(CAST(db.role_cod AS VARCHAR)))
        END AS role_cod
    FROM tmp_case_flags cf
    LEFT JOIN (
        SELECT DISTINCT primaryid, role_cod
        FROM tmp_drug_base
    ) db
        ON db.primaryid = cf.primaryid
    WHERE cf.covid_period IS NOT NULL
),
agg AS (
    SELECT
        role_cod,
        COUNT(DISTINCT primaryid) AS n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_n
    FROM base
    GROUP BY role_cod
),
den AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_n,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_total_n
    FROM base
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    a.role_cod,
    COALESCE(lh.label_hu, a.role_cod) AS role_cod_label_hu,
    a.n,
    d.total_n,
    a.focus_n,
    d.focus_total_n,
    100.0 * a.focus_n / NULLIF(d.focus_total_n, 0) AS category_pct,
    100.0 * a.n / NULLIF(d.total_n, 0) AS population_category_pct
FROM agg a
CROSS JOIN den d
LEFT JOIN ref_value_labels_hu lh
    ON lh.domain = 'role_cod'
    AND lh.code = a.role_cod;

-- Szakdolgozat: ország top-15 fókusz esetszám szerint + „Egyéb” (teljes lista külön táblában marad)
DROP TABLE IF EXISTS tmp_focus_country_distribution_thesis;
CREATE TEMP TABLE tmp_focus_country_distribution_thesis AS
WITH src AS (
    SELECT
        covid_period,
        reporter_country,
        n,
        total_n,
        focus_n,
        focus_total_n,
        category_pct,
        population_category_pct
    FROM tmp_focus_country_distribution
    UNION ALL
    SELECT
        covid_period,
        reporter_country,
        n,
        total_n,
        focus_n,
        focus_total_n,
        category_pct,
        population_category_pct
    FROM tmp_focus_country_distribution_combined
),
ranked AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY covid_period
            ORDER BY focus_n DESC, reporter_country ASC
        ) AS rk
    FROM src
),
topk AS (
    SELECT
        covid_period,
        reporter_country AS reporter_country_code,
        reporter_country AS reporter_country_label_hu,
        n,
        total_n,
        focus_n,
        focus_total_n
    FROM ranked
    WHERE rk <= 15
),
agg_other AS (
    SELECT
        r.covid_period,
        'Egyéb' AS reporter_country_code,
        'Egyéb' AS reporter_country_label_hu,
        SUM(r.n) AS n,
        MAX(r.total_n) AS total_n,
        SUM(r.focus_n) AS focus_n,
        MAX(r.focus_total_n) AS focus_total_n
    FROM ranked r
    WHERE r.rk > 15
    GROUP BY r.covid_period
),
merged AS (
    SELECT * FROM topk
    UNION ALL
    SELECT * FROM agg_other
)
SELECT
    m.covid_period,
    m.reporter_country_code,
    m.reporter_country_label_hu,
    m.n,
    m.total_n,
    m.focus_n,
    m.focus_total_n,
    100.0 * m.focus_n / NULLIF(m.focus_total_n, 0) AS category_pct,
    100.0 * m.n / NULLIF(m.total_n, 0) AS population_category_pct
FROM merged m;

DROP TABLE IF EXISTS tmp_bonus_summary_combined;
CREATE TEMP TABLE tmp_bonus_summary_combined AS
WITH report_counts AS (
    SELECT
        COUNT(DISTINCT primaryid) AS total_reports,
        COUNT(DISTINCT CASE WHEN is_focus_case = 1 THEN primaryid END) AS focus_reports
    FROM tmp_case_flags
    WHERE covid_period IS NOT NULL
),
age_stats AS (
    SELECT
        AVG(age_num) AS avg_age,
        quantile_cont(age_num, 0.25) AS age_q1,
        quantile_cont(age_num, 0.75) AS age_q3
    FROM tmp_focus_case_demo
    WHERE age_num IS NOT NULL
)
SELECT
    'Összes elemzett időszak' AS covid_period,
    r.total_reports,
    r.focus_reports,
    100.0 * r.focus_reports / NULLIF(r.total_reports, 0) AS proportion_pct,
    a.avg_age,
    a.age_q1,
    a.age_q3
FROM report_counts r
LEFT JOIN age_stats a
    ON TRUE;

-- ==========================================================
-- Persisted summary tables (non-TEMP, Python can read directly)
-- Export (Model_Drift_Analysis.ipynb): period_counts_summary,
-- focus_numeric_period_summary, rrf_atc_l1_period_summary, focus_sex_distribution_summary,
-- focus_rept_cod_distribution_summary, focus_country_distribution_summary,
-- focus_country_distribution_thesis_summary, focus_outcome_distribution_summary,
-- bonus_summary_period_summary, covid_period_wide_summary, covid_period_master_summary,
-- focus_if_code_distribution_summary, focus_occp_cod_distribution_summary,
-- focus_age_grp_distribution_summary, focus_role_cod_distribution_summary
-- Régi összevont-only táblák törlése (egyetlen forrás: *_summary + UNION összesítő sor)
-- ==========================================================
DROP TABLE IF EXISTS period_counts_combined_summary;
DROP TABLE IF EXISTS focus_numeric_combined_summary;
DROP TABLE IF EXISTS rrf_atc_l1_combined_summary;
DROP TABLE IF EXISTS focus_sex_distribution_combined_summary;
DROP TABLE IF EXISTS focus_reporter_distribution_combined_summary;
DROP TABLE IF EXISTS focus_reporter_distribution_summary;
DROP TABLE IF EXISTS focus_country_distribution_combined_summary;
DROP TABLE IF EXISTS focus_outcome_distribution_combined_summary;
DROP TABLE IF EXISTS bonus_summary_combined_summary;
DROP TABLE IF EXISTS covid_period_wide_combined_summary;
DROP TABLE IF EXISTS covid_period_master_combined_summary;

DROP TABLE IF EXISTS period_counts_summary;
CREATE OR REPLACE TABLE period_counts_summary AS
SELECT * FROM tmp_period_counts
UNION ALL
SELECT * FROM tmp_period_counts_combined;

DROP TABLE IF EXISTS focus_numeric_period_summary;
CREATE OR REPLACE TABLE focus_numeric_period_summary AS
SELECT * FROM tmp_focus_numeric_period
UNION ALL
SELECT * FROM tmp_focus_numeric_combined;

DROP TABLE IF EXISTS rrf_atc_l1_period_summary;
CREATE OR REPLACE TABLE rrf_atc_l1_period_summary AS
SELECT * FROM tmp_rrf_atc_l1_period
UNION ALL
SELECT * FROM tmp_rrf_atc_l1_combined;

DROP TABLE IF EXISTS focus_sex_distribution_summary;
CREATE OR REPLACE TABLE focus_sex_distribution_summary AS
SELECT * FROM tmp_focus_sex_distribution
UNION ALL
SELECT * FROM tmp_focus_sex_distribution_combined;

DROP TABLE IF EXISTS focus_rept_cod_distribution_summary;
CREATE OR REPLACE TABLE focus_rept_cod_distribution_summary AS
SELECT * FROM tmp_focus_rept_cod_distribution
UNION ALL
SELECT * FROM tmp_focus_rept_cod_distribution_combined;

DROP TABLE IF EXISTS focus_country_distribution_summary;
CREATE OR REPLACE TABLE focus_country_distribution_summary AS
SELECT * FROM tmp_focus_country_distribution
UNION ALL
SELECT * FROM tmp_focus_country_distribution_combined;

DROP TABLE IF EXISTS focus_country_distribution_thesis_summary;
CREATE OR REPLACE TABLE focus_country_distribution_thesis_summary AS
SELECT * FROM tmp_focus_country_distribution_thesis;

DROP TABLE IF EXISTS focus_outcome_distribution_summary;
CREATE OR REPLACE TABLE focus_outcome_distribution_summary AS
SELECT * FROM tmp_focus_outcome_distribution
UNION ALL
SELECT * FROM tmp_focus_outcome_distribution_combined;

DROP TABLE IF EXISTS focus_if_code_distribution_summary;
CREATE OR REPLACE TABLE focus_if_code_distribution_summary AS
SELECT * FROM tmp_focus_if_code_distribution
UNION ALL
SELECT * FROM tmp_focus_if_code_distribution_combined;

DROP TABLE IF EXISTS focus_occp_cod_distribution_summary;
CREATE OR REPLACE TABLE focus_occp_cod_distribution_summary AS
SELECT * FROM tmp_focus_occp_cod_distribution
UNION ALL
SELECT * FROM tmp_focus_occp_cod_distribution_combined;

DROP TABLE IF EXISTS focus_age_grp_distribution_summary;
CREATE OR REPLACE TABLE focus_age_grp_distribution_summary AS
SELECT * FROM tmp_focus_age_grp_distribution
UNION ALL
SELECT * FROM tmp_focus_age_grp_distribution_combined;

DROP TABLE IF EXISTS focus_role_cod_distribution_summary;
CREATE OR REPLACE TABLE focus_role_cod_distribution_summary AS
SELECT * FROM tmp_focus_role_cod_distribution
UNION ALL
SELECT * FROM tmp_focus_role_cod_distribution_combined;

DROP TABLE IF EXISTS bonus_summary_period_summary;
CREATE OR REPLACE TABLE bonus_summary_period_summary AS
SELECT * FROM tmp_bonus_summary_period
UNION ALL
SELECT * FROM tmp_bonus_summary_combined;

-- Wide: 3 félév + 1 összesítő sor
DROP TABLE IF EXISTS covid_period_wide_summary;
CREATE OR REPLACE TABLE covid_period_wide_summary AS
SELECT
    CASE p.covid_period
        WHEN 'Pandémia előtti időszak' THEN 1
        WHEN 'Első félév (WHO járványnak nyilvánítás)' THEN 2
        WHEN 'Második félév' THEN 3
        WHEN 'Összes elemzett időszak' THEN 4
        ELSE NULL
    END AS timeframe_order,
    p.covid_period,
    p.total_reports AS total_reports_n,
    p.focus_reports AS focus_reports_n,
    p.focus_proportion_pct,
    1.0 * p.focus_reports / NULLIF(p.total_reports, 0) AS focus_rrf,
    n.n_age,
    n.median_age,
    n.age_q1,
    n.age_q3,
    b.avg_age,
    n.avg_daily_focus_reports,
    n.median_daily_focus_reports,
    n.daily_focus_reports_q1 AS daily_focus_cases_q1,
    n.daily_focus_reports_q3 AS daily_focus_cases_q3,
    n.median_daily_nonfocus_reports,
    n.daily_nonfocus_reports_q1,
    n.daily_nonfocus_reports_q3,
    n.avg_daily_total_reports,
    n.median_daily_total_reports,
    n.daily_total_reports_q1 AS daily_total_cases_q1,
    n.daily_total_reports_q3 AS daily_total_cases_q3
FROM period_counts_summary p
LEFT JOIN focus_numeric_period_summary n
    ON n.covid_period = p.covid_period
LEFT JOIN bonus_summary_period_summary b
    ON b.covid_period = p.covid_period
ORDER BY timeframe_order;

-- One unified period-level calculated summary table (long format)
DROP TABLE IF EXISTS covid_period_master_summary;
CREATE OR REPLACE TABLE covid_period_master_summary AS
SELECT
    p.covid_period,
    'period_counts' AS summary_group,
    'total_reports' AS metric_name,
    CAST(p.total_reports AS DOUBLE) AS metric_value
FROM period_counts_summary p
UNION ALL
SELECT p.covid_period, 'period_counts', 'focus_reports', CAST(p.focus_reports AS DOUBLE)
FROM period_counts_summary p
UNION ALL
SELECT p.covid_period, 'period_counts', 'focus_proportion_pct', p.focus_proportion_pct
FROM period_counts_summary p
UNION ALL
SELECT n.covid_period, 'numeric', 'median_age', n.median_age
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'age_q1', n.age_q1
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'age_q3', n.age_q3
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'avg_daily_focus_reports', n.avg_daily_focus_reports
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'median_daily_focus_reports', n.median_daily_focus_reports
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_focus_reports_q1', n.daily_focus_reports_q1
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_focus_reports_q3', n.daily_focus_reports_q3
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'avg_daily_total_reports', n.avg_daily_total_reports
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'median_daily_total_reports', n.median_daily_total_reports
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_total_reports_q1', n.daily_total_reports_q1
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_total_reports_q3', n.daily_total_reports_q3
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'median_daily_nonfocus_reports', n.median_daily_nonfocus_reports
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_nonfocus_reports_q1', n.daily_nonfocus_reports_q1
FROM focus_numeric_period_summary n
UNION ALL
SELECT n.covid_period, 'numeric', 'daily_nonfocus_reports_q3', n.daily_nonfocus_reports_q3
FROM focus_numeric_period_summary n
UNION ALL
SELECT r.covid_period, 'rrf_atc_l1', COALESCE(r.atc_group_l1, 'N/A'), r.rrf
FROM rrf_atc_l1_period_summary r
UNION ALL
SELECT s.covid_period, 'sex_pct', COALESCE(s.sex_label_hu, s.sex_code, 'N/A'), s.category_pct
FROM focus_sex_distribution_summary s
UNION ALL
SELECT s.covid_period, 'sex_pct_population', COALESCE(s.sex_label_hu, s.sex_code, 'N/A'), s.population_category_pct
FROM focus_sex_distribution_summary s
UNION ALL
SELECT rp.covid_period, 'rept_cod_pct', COALESCE(rp.rept_cod_label_hu, rp.rept_cod, 'N/A'), rp.category_pct
FROM focus_rept_cod_distribution_summary rp
UNION ALL
SELECT rp.covid_period, 'rept_cod_pct_population', COALESCE(rp.rept_cod_label_hu, rp.rept_cod, 'N/A'), rp.population_category_pct
FROM focus_rept_cod_distribution_summary rp
UNION ALL
SELECT c.covid_period, 'country_pct', COALESCE(c.reporter_country, 'N/A'), c.category_pct
FROM focus_country_distribution_summary c
UNION ALL
SELECT c.covid_period, 'country_pct_population', COALESCE(c.reporter_country, 'N/A'), c.population_category_pct
FROM focus_country_distribution_summary c
UNION ALL
SELECT ct.covid_period, 'country_thesis_pct', COALESCE(ct.reporter_country_label_hu, ct.reporter_country_code, 'N/A'), ct.category_pct
FROM focus_country_distribution_thesis_summary ct
UNION ALL
SELECT ct.covid_period, 'country_thesis_pct_population', COALESCE(ct.reporter_country_label_hu, ct.reporter_country_code, 'N/A'), ct.population_category_pct
FROM focus_country_distribution_thesis_summary ct
UNION ALL
SELECT o.covid_period, 'outcome_pct', COALESCE(o.outcome_label_hu, o.outc_cod, 'N/A'), o.category_pct
FROM focus_outcome_distribution_summary o
UNION ALL
SELECT o.covid_period, 'outcome_pct_population', COALESCE(o.outcome_label_hu, o.outc_cod, 'N/A'), o.population_category_pct
FROM focus_outcome_distribution_summary o
UNION ALL
SELECT f.covid_period, 'i_f_code_pct', COALESCE(f.i_f_code_label_hu, f.i_f_code, 'N/A'), f.category_pct
FROM focus_if_code_distribution_summary f
UNION ALL
SELECT f.covid_period, 'i_f_code_pct_population', COALESCE(f.i_f_code_label_hu, f.i_f_code, 'N/A'), f.population_category_pct
FROM focus_if_code_distribution_summary f
UNION ALL
SELECT x.covid_period, 'occp_cod_pct', COALESCE(x.occp_cod_label_hu, x.occp_cod, 'N/A'), x.category_pct
FROM focus_occp_cod_distribution_summary x
UNION ALL
SELECT x.covid_period, 'occp_cod_pct_population', COALESCE(x.occp_cod_label_hu, x.occp_cod, 'N/A'), x.population_category_pct
FROM focus_occp_cod_distribution_summary x
UNION ALL
SELECT g.covid_period, 'age_grp_pct', COALESCE(g.age_grp_label_hu, g.age_grp, 'N/A'), g.category_pct
FROM focus_age_grp_distribution_summary g
UNION ALL
SELECT g.covid_period, 'age_grp_pct_population', COALESCE(g.age_grp_label_hu, g.age_grp, 'N/A'), g.population_category_pct
FROM focus_age_grp_distribution_summary g
UNION ALL
SELECT z.covid_period, 'role_cod_pct', COALESCE(z.role_cod_label_hu, z.role_cod, 'N/A'), z.category_pct
FROM focus_role_cod_distribution_summary z
UNION ALL
SELECT z.covid_period, 'role_cod_pct_population', COALESCE(z.role_cod_label_hu, z.role_cod, 'N/A'), z.population_category_pct
FROM focus_role_cod_distribution_summary z;

-- ==========================================================
-- Final output queries: persisted summary tables only
-- ==========================================================
SELECT * FROM covid_period_wide_summary;
SELECT * FROM period_counts_summary;
SELECT * FROM focus_numeric_period_summary;
SELECT * FROM rrf_atc_l1_period_summary;
SELECT * FROM focus_sex_distribution_summary;
SELECT * FROM focus_rept_cod_distribution_summary;
SELECT * FROM focus_country_distribution_summary;
SELECT * FROM focus_country_distribution_thesis_summary;
SELECT * FROM focus_outcome_distribution_summary;
SELECT * FROM focus_if_code_distribution_summary;
SELECT * FROM focus_occp_cod_distribution_summary;
SELECT * FROM focus_age_grp_distribution_summary;
SELECT * FROM focus_role_cod_distribution_summary;
SELECT * FROM bonus_summary_period_summary;
SELECT * FROM covid_period_master_summary;