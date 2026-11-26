#standardSQL
-- GoogleSQL (BigQuery Standard SQL), MIMIC-IV v3.1. One query returns aggregate results.
-- The unit of analysis is the ICU stay for each agent. A stay can contribute to more than one agent.
-- t0 is the first recorded IV prescription start for the agent during the ICU stay. It may continue an earlier course.
-- The 48 h cohort requires outtime > t0 + 48 h. The collection window is [t0 − 24 h, t0 + 48 h]
-- within the same hospital admission, including time before ICU entry. Admission IDs and times are not imputed.
-- Both the S/I/R and R indicators require at least one isolate with a direct test for the prescribed agent.
-- The 48 h indicator requires the row's last update to fall between collection and t48, inclusive.
-- This update can precede t0. The time the result was first communicated is unavailable.
-- This audit measures data coverage. Empiric prescribing intent, drug administration and clinical bacteremia were not adjudicated.
WITH agents AS (
  -- The rx patterns match lowercase prescription names. The ast patterns match laboratory names
  -- after lowercasing and removing punctuation and spaces. Each match must identify the same agent.
  SELECT 'ceftriaxone' AS agent, 'ceftriaxone' AS rx, '^ceftriaxone$' AS ast
  UNION ALL SELECT 'cefepime', 'cefepime|maxipime', '^cefepime$'
  UNION ALL SELECT 'ceftazidime', 'ceftazidime|fortaz|tazicef', '^ceftazidime$'
  UNION ALL SELECT 'piperacillin_tazobactam',
     'piperacillin[^a-z]*(sodium[^a-z]*)?(and[^a-z]*)?taz|pip[^a-z]+taz|zosyn',
     '^(piperacillin|pip)(tazobactam|tazobac|tazo|taz)$'
  UNION ALL SELECT 'meropenem', 'meropenem|merrem', '^meropenem$'
  UNION ALL SELECT 'ertapenem', 'ertapenem|invanz', '^ertapenem$'
  UNION ALL SELECT 'vancomycin', 'vancomycin|vancocin', '^vancomycin$'
  UNION ALL SELECT 'ciprofloxacin', 'ciprofloxacin|cipro([^a-z]|$)', '^ciprofloxacin$'
),
order_starts AS (
  SELECT m.agent, i.subject_id, i.hadm_id, i.stay_id, i.outtime, MIN(p.starttime) AS t0
  FROM `physionet-data.mimiciv_3_1_icu.icustays` AS i
  JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` AS p
    ON p.subject_id = i.subject_id AND p.hadm_id = i.hadm_id
    AND p.starttime >= i.intime AND p.starttime < i.outtime
  JOIN agents AS m ON REGEXP_CONTAINS(LOWER(p.drug), m.rx)
  WHERE p.route = 'IV'
    -- Exclude newer combinations with a different spectrum and susceptibility test. Retain piperacillin/tazobactam.
    AND NOT REGEXP_CONTAINS(LOWER(p.drug), 'avibactam|vaborbactam|enmetazobactam|zidebactam')
  GROUP BY m.agent, i.subject_id, i.hadm_id, i.stay_id, i.outtime
),
episodes AS (
  SELECT order_starts.*, DATETIME_ADD(t0, INTERVAL 48 HOUR) AS t48
  FROM order_starts
),
micro AS (
  SELECT micro_specimen_id, subject_id, hadm_id, charttime, storetime,
    REGEXP_REPLACE(LOWER(TRIM(ab_name)), '[^a-z0-9]', '') AS normalized_test_name,
    UPPER(TRIM(interpretation)) AS sir,
    (org_itemid IS NOT NULL OR NULLIF(TRIM(org_name), '') IS NOT NULL)
      AND COALESCE(org_itemid, -1) <> 90856
      AND NOT REGEXP_CONTAINS(UPPER(TRIM(COALESCE(org_name, ''))),
        '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])') AS has_organism
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT b.micro_specimen_id, MIN(b.subject_id) AS subject_id, MIN(b.hadm_id) AS hadm_id,
    MIN(b.charttime) AS collection_time, MAX(CASE WHEN b.has_organism THEN 1 ELSE 0 END) AS has_organism
  FROM micro AS b
  GROUP BY b.micro_specimen_id
  HAVING COUNT(DISTINCT b.subject_id) = 1
    AND COUNT(DISTINCT b.hadm_id) = 1
    AND COUNT(DISTINCT b.charttime) = 1
),
matched_direct_tests AS (
  SELECT t.micro_specimen_id, m.agent, t.sir, t.storetime
  FROM micro AS t
  JOIN agents AS m ON REGEXP_CONTAINS(t.normalized_test_name, m.ast)
  WHERE t.has_organism AND t.sir IN ('S', 'I', 'R')
),
per_icu_stay AS (
  SELECT e.agent, e.stay_id, e.outtime > e.t48 AS observable_through_48h,
    MAX(CASE WHEN b.micro_specimen_id IS NOT NULL THEN 1 ELSE 0 END) AS blood_culture,
    COALESCE(MAX(b.has_organism), 0) AS organism,
    MAX(CASE WHEN t.sir IS NOT NULL THEN 1 ELSE 0 END) AS sir_ever_recorded,
    MAX(CASE WHEN t.storetime BETWEEN b.collection_time AND e.t48 THEN 1 ELSE 0 END) AS sir_recorded_by_48h,
    MAX(CASE WHEN t.sir = 'R' THEN 1 ELSE 0 END) AS r_ever_recorded,
    MAX(CASE WHEN t.sir = 'R' AND t.storetime BETWEEN b.collection_time AND e.t48
             THEN 1 ELSE 0 END) AS r_recorded_by_48h
  FROM episodes AS e
  LEFT JOIN specimens AS b
    ON e.outtime > e.t48
    AND b.subject_id = e.subject_id AND b.hadm_id = e.hadm_id
    AND b.collection_time BETWEEN DATETIME_SUB(e.t0, INTERVAL 24 HOUR) AND e.t48
  LEFT JOIN matched_direct_tests AS t ON t.micro_specimen_id = b.micro_specimen_id AND t.agent = e.agent
  GROUP BY e.agent, e.stay_id, e.outtime, e.t48
)
SELECT m.agent, COUNT(s.stay_id) AS n_stays_with_iv_start, COUNTIF(s.observable_through_48h) AS n_stays_observable_through_48h,
  COALESCE(SUM(s.blood_culture), 0) AS n_stays_with_blood_culture,
  COALESCE(SUM(s.organism), 0) AS n_stays_with_organism,
  COALESCE(SUM(s.sir_ever_recorded), 0) AS n_stays_with_sir_ever_recorded, COALESCE(SUM(s.sir_recorded_by_48h), 0) AS n_stays_with_sir_by_48h,
  COALESCE(SUM(s.r_ever_recorded), 0) AS n_stays_with_r_ever_recorded, COALESCE(SUM(s.r_recorded_by_48h), 0) AS n_stays_with_r_by_48h
FROM agents AS m
LEFT JOIN per_icu_stay AS s ON s.agent = m.agent
GROUP BY m.agent
ORDER BY n_stays_with_sir_ever_recorded DESC, m.agent;
