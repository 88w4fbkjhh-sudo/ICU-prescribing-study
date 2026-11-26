#standardSQL
WITH adult_icu_stays AS (
  SELECT i.subject_id, i.hadm_id, i.stay_id, i.intime, i.outtime
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p USING (subject_id)
  WHERE p.anchor_age + EXTRACT(YEAR FROM i.intime) - p.anchor_year >= 18
),
micro AS (
  SELECT micro_specimen_id AS specimen_id, subject_id, hadm_id, charttime, storetime,
    org_itemid AS organism_code, isolate_num AS isolate_number, NULLIF(UPPER(TRIM(org_name)), '') AS organism_name,
    ab_itemid AS test_code, UPPER(TRIM(ab_name)) AS test, UPPER(TRIM(interpretation)) AS sir
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT m.specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id,
    MIN(m.charttime) AS collection_time
  FROM micro m GROUP BY m.specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1 AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
),
target_rows AS (
  SELECT m.*
  FROM micro m
  WHERE m.organism_code IN (80002,80004) AND m.isolate_number IS NOT NULL
    AND NOT REGEXP_CONTAINS(COALESCE(m.organism_name,''),
      '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
  QUALIFY MIN(m.organism_name) OVER w = MAX(m.organism_name) OVER w
    AND MIN(m.organism_name) OVER w = CASE m.organism_code WHEN 80002 THEN 'ESCHERICHIA COLI'
                                       WHEN 80004 THEN 'KLEBSIELLA PNEUMONIAE' END
  WINDOW w AS (PARTITION BY m.specimen_id, m.organism_code, m.isolate_number)
),
direct_tests AS (
  SELECT t.specimen_id, t.organism_code, t.isolate_number, t.test_code, t.sir,
    IF(t.storetime >= t.charttime, t.storetime, NULL) AS test_update_time
  FROM target_rows t
  WHERE t.sir IN ('S','I','R') AND CONCAT(CAST(t.test_code AS STRING), ' ', t.test) IN (
    '90022 AMPICILLIN/SULBACTAM','90028 CEFEPIME','90017 CEFTAZIDIME',
    '90018 CEFTRIAXONE','90019 CIPROFLOXACIN','90012 GENTAMICIN','90013 TOBRAMYCIN',
    '90005 CEFAZOLIN','90008 TRIMETHOPRIM/SULFA','90029 MEROPENEM','90026 PIPERACILLIN/TAZO',
    '90004 AMPICILLIN','90014 AMIKACIN','90023 CEFUROXIME','90021 PIPERACILLIN',
    '90011 TETRACYCLINE','90957 ERTAPENEM','90020 IMIPENEM','90949 FOSFOMYCIN','90025 LEVOFLOXACIN')
),
index_times AS (
  SELECT d.*, MIN(test_update_time) OVER (PARTITION BY specimen_id,organism_code,isolate_number) AS index_time FROM direct_tests d
),
per_test AS (
  SELECT specimen_id,organism_code,isolate_number,test_code,index_time, MIN(test_update_time) AS first_test_time, MAX(test_update_time) AS last_test_time,
    COUNT(DISTINCT IF(test_update_time=index_time,sir,NULL)) AS n_distinct_sir_at_index,
    COUNTIF(test_update_time IS NULL)>0 AS has_invalid_test_time
  FROM index_times GROUP BY specimen_id,organism_code,isolate_number,test_code,index_time
),
per_isolate AS (
  SELECT specimen_id,organism_code,isolate_number,index_time, COUNT(*) AS n_tests,
    COUNTIF(first_test_time=index_time) AS n_tests_at_index,
    COUNTIF(last_test_time>first_test_time)>0 AS has_later_repeat_test,
    COUNTIF(n_distinct_sir_at_index>1)>0 AS conflict,
    COUNTIF(has_invalid_test_time)>0 AS uncertain_timing
  FROM per_test GROUP BY specimen_id,organism_code,isolate_number,index_time
),
stay_assignment AS (
  SELECT z.specimen_id,z.organism_code,z.isolate_number, COUNT(DISTINCT IF(z.index_time>=i.intime AND (z.index_time<i.outtime OR i.outtime IS NULL),i.stay_id,NULL)) AS n_matching_icu_stays,
    MIN(IF(z.index_time>=i.intime AND z.index_time<i.outtime,i.stay_id,NULL)) AS assigned_stay_id,
    COUNTIF(i.outtime IS NULL)=0 AND z.index_time>=MAX(i.outtime) AS at_or_after_last_icu_exit
  FROM per_isolate z JOIN specimens b USING (specimen_id)
  JOIN adult_icu_stays i ON b.subject_id=i.subject_id AND b.hadm_id=i.hadm_id
  GROUP BY z.specimen_id,z.organism_code,z.isolate_number,z.index_time
),
isolate_cohort AS (
  SELECT z.*, b.subject_id,b.collection_time,l.assigned_stay_id,l.at_or_after_last_icu_exit,l.n_matching_icu_stays,
    l.n_matching_icu_stays=1 AND l.assigned_stay_id IS NOT NULL AS in_icu
  FROM per_isolate z JOIN stay_assignment l USING (specimen_id,organism_code,isolate_number) JOIN specimens b USING (specimen_id)
),
earliest_events AS (
  SELECT l.* FROM isolate_cohort l WHERE in_icu
  QUALIFY DENSE_RANK() OVER (PARTITION BY subject_id ORDER BY index_time)=1
),
patients AS (
  SELECT p.*, COUNT(*) OVER (PARTITION BY subject_id) AS n_tied_earliest_isolates FROM earliest_events p
),
cohort_flow AS (
  SELECT COALESCE(SUM(n_tests),0) AS isolate_test_pairs_in_icu_admissions, COUNT(*) AS isolates_in_icu_admissions,
    COUNTIF(index_time IS NULL) AS isolates_without_index_time,
    COUNTIF(index_time IS NOT NULL AND n_matching_icu_stays=0) AS isolates_outside_icu,
    COUNTIF(n_matching_icu_stays=0 AND at_or_after_last_icu_exit) AS outside_icu_at_or_after_last_exit,
    COUNTIF(n_matching_icu_stays>1 OR (n_matching_icu_stays=1 AND assigned_stay_id IS NULL)) AS isolates_with_uncertain_icu_stay_assignment,
    COUNTIF(in_icu) AS isolates_in_icu, COUNT(DISTINCT IF(in_icu,specimen_id,NULL)) AS specimens_in_icu,
    COUNT(DISTINCT IF(in_icu,assigned_stay_id,NULL)) AS icu_stays,
    COUNT(DISTINCT IF(in_icu,subject_id,NULL)) AS patients_in_icu
  FROM isolate_cohort
),
outcome AS (
  SELECT COUNT(DISTINCT IF(n_tied_earliest_isolates>1,subject_id,NULL)) AS patients_with_tied_earliest_isolates,
    COUNTIF(n_tied_earliest_isolates=1) AS patients_with_unique_index_isolate,
    COUNTIF(n_tied_earliest_isolates=1 AND n_tests_at_index=n_tests) AS index_patients_with_all_tests_at_index,
    COUNTIF(n_tied_earliest_isolates=1 AND has_later_repeat_test) AS index_patients_with_later_repeat_test,
    COUNTIF(n_tied_earliest_isolates=1 AND conflict) AS index_patients_with_conflicting_sir_at_index,
    COUNTIF(n_tied_earliest_isolates=1 AND uncertain_timing) AS index_patients_with_row_lacking_valid_time,
    APPROX_QUANTILES(IF(n_tied_earliest_isolates=1,DATETIME_DIFF(index_time,collection_time,MINUTE)/60.0,NULL),4)
      AS hours_from_collection_to_index
  FROM patients
)
SELECT f.*, r.* EXCEPT(hours_from_collection_to_index),
  ROUND(r.hours_from_collection_to_index[SAFE_OFFSET(1)],1) AS hours_p25,
  ROUND(r.hours_from_collection_to_index[SAFE_OFFSET(2)],1) AS hours_median,
  ROUND(r.hours_from_collection_to_index[SAFE_OFFSET(3)],1) AS hours_p75
FROM cohort_flow f CROSS JOIN outcome r;
