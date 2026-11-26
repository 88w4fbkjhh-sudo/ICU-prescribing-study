#standardSQL
-- Q08. Find the first documented match between a definite active IV prescription and a direct S result in (index time, index time + 24 h].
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
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time,
    ARRAY_AGG(STRUCT(test_code, sir, test_update_time)) AS results
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time,
    MAX(i.outtime) AS icu_exit_time, ANY_VALUE(z.results) AS results
  FROM index_times z JOIN specimens b USING (specimen_id)
  JOIN adult_icu_stays i ON i.subject_id=b.subject_id AND i.hadm_id=b.hadm_id
    AND z.index_time>=i.intime AND (z.index_time<i.outtime OR i.outtime IS NULL)
  GROUP BY b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time
  HAVING COUNT(DISTINCT i.stay_id)=1 AND COUNTIF(i.outtime IS NOT NULL)>0
),
earliest_events AS (
  SELECT a.* FROM in_icu a
  QUALIFY DENSE_RANK() OVER (PARTITION BY subject_id ORDER BY index_time)=1
),
cohort AS (
  SELECT p.* EXCEPT(results), DATETIME_ADD(index_time, INTERVAL 24 HOUR) AS followup_horizon,
    ARRAY(
      SELECT AS STRUCT test_code,
        IF(COUNT(DISTINCT IF(test_update_time=p.index_time,sir,NULL))=1,
           MIN(IF(test_update_time=p.index_time,sir,NULL)),NULL) AS sir,
        COUNTIF(test_update_time IS NULL OR test_update_time<>p.index_time)=0 AND COUNT(DISTINCT sir)=1 AS stable
      FROM UNNEST(p.results) GROUP BY test_code
    ) AS panel
  FROM earliest_events p
  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1
),
catalog AS (
  SELECT d.agent, d.ast_code, product_code,
    product_code IN UNNEST(SPLIT(d.standard_codes,' ')) AS is_standard
  FROM UNNEST([
    STRUCT('AMIKACIN' AS agent, 90014 AS ast_code, 'AMIK500' AS standard_codes, 'AMIKDBRX' AS special_codes),
    STRUCT('AMPICILLIN', 90004, 'AMP1I', ''),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'UNAS1.5I UNAS3I', 'UNAS3GC'),
    STRUCT('AZTREONAM', CAST(NULL AS INT64), 'AZTR1000FB AZTR1000I AZTR1I AZTR1IVPB AZTR2FB AZTR2I', ''),
    STRUCT('CEFAZOLIN', 90005, 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100', ''),
    STRUCT('CEFEPIME', 90028, 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I', 'CEFE1000GC'),
    STRUCT('CEFTAROLINE', CAST(NULL AS INT64), 'CEFT600I', ''),
    STRUCT('CEFTAZIDIME', 90017, 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP', ''),
    STRUCT('CEFTAZIDIME/AVIBACTAM', CAST(NULL AS INT64), 'AVYC2.5I', ''),
    STRUCT('CEFTRIAXONE', 90018, 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F', ''),
    STRUCT('CIPROFLOXACIN', 90019, 'CIPR200PM CIPR400PM CIPRO400I', ''),
    STRUCT('CLINDAMYCIN', CAST(NULL AS INT64), 'CLIN600I CLIN9000I CLIN900PM', ''),
    STRUCT('DAPTOMYCIN', CAST(NULL AS INT64), 'DAPT350I DAPT500I DAPT500V', ''),
    STRUCT('DOXYCYCLINE', CAST(NULL AS INT64), 'DOXY100I', ''),
    STRUCT('ERTAPENEM', 90957, 'ERTA1I', ''),
    STRUCT('ERYTHROMYCIN', CAST(NULL AS INT64), 'ERYT500I', ''),
    STRUCT('GENTAMICIN', 90012, 'GENT100PM GENT120FD GENT60PM GENT80I', 'GENTDBRX'),
    STRUCT('LEVOFLOXACIN', 90025, 'LEVO250PM LEVO500PM LEVO750 LEVO750PM', 'LEVO750PMGC'),
    STRUCT('LINEZOLID', CAST(NULL AS INT64), 'LINE600I', ''),
    STRUCT('MEROPENEM', 90029, 'MERO1000I MERO1I MERO500I', 'MERO1000GC MERODESEN'),
    STRUCT('METRONIDAZOLE', CAST(NULL AS INT64), 'METR500PM', ''),
    STRUCT('NAFCILLIN', CAST(NULL AS INT64), 'NAFC2F', ''),
    STRUCT('PIPERACILLIN/TAZOBACTAM', 90026, 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB', ''),
    STRUCT('STREPTOMYCIN', CAST(NULL AS INT64), 'STRE1I', ''),
    STRUCT('TIGECYCLINE', CAST(NULL AS INT64), 'TIGE50I', ''),
    STRUCT('TOBRAMYCIN', 90013, 'TOBR80I', 'TOBRDBRX'),
    STRUCT('TRIMETHOPRIM/SULFAMETHOXAZOLE', 90008, 'BACT10I', ''),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'VAN1250NS VANC1F VANC1I VANC1IADAPT VANC500F VANC500I VANC750F VANCO10I', 'VANCODBP')
  ]) d CROSS JOIN UNNEST(SPLIT(CONCAT(d.standard_codes,' ',d.special_codes),' ')) product_code
  WHERE product_code<>''
),
orders AS (
  SELECT c.*, a.deathtime, a.hospital_expire_flag, a.hadm_id IS NOT NULL AS has_admission_record,
    p.subject_id IS NOT NULL AS has_prescription_row, p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS product_code, UPPER(TRIM(p.route)) AS route_code,
    UPPER(TRIM(p.drug_type)) AS order_type, UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.admissions` a USING(subject_id,hadm_id)
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
baseline AS (
  SELECT o.subject_id, o.organism_code, o.index_time, o.followup_horizon,
    LEAST(icu_exit_time,COALESCE(deathtime,icu_exit_time)) AS followup_end,
    IF(deathtime<=icu_exit_time,'death','icu_exit') AS followup_end_reason,
    has_admission_record AND (deathtime>=index_time OR (deathtime IS NULL AND hospital_expire_flag=0))
      AS valid_chronology,
    NOT EXISTS(SELECT 1 FROM UNNEST(o.panel) x WHERE NOT x.stable) AS stable_panel,
    o.has_prescription_row, o.order_start, o.order_stop,
    COALESCE(d.agent,IF(drug_name='AMP' AND o.product_code='AMP' AND order_type='BASE' AND route_code='IV',
                           'UNRESOLVED_AMP',NULL)) AS agent,
    COALESCE(d.is_standard AND route_code<>'PB',FALSE) AS standard,
    (SELECT x.sir FROM UNNEST(o.panel) x WHERE x.test_code=d.ast_code) AS sir
  FROM orders o LEFT JOIN catalog d
    ON o.product_code=d.product_code AND order_type='MAIN' AND route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
order_windows AS (
  SELECT b.*,
    order_start<=index_time AND index_time<order_stop AS active_at_index,
    (order_start IS NULL AND (order_stop IS NULL OR order_stop>index_time))
      OR (order_start<=index_time AND (order_stop IS NULL OR order_stop<=order_start)) AS uncertain_timing,
    GREATEST(DATETIME_ADD(index_time,INTERVAL 1 MICROSECOND), COALESCE(order_start,index_time)) AS earliest_possible_time
  FROM baseline b
),
agents AS (
  SELECT subject_id, organism_code, index_time, followup_horizon, followup_end, followup_end_reason, valid_chronology, stable_panel,
    agent, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(standard AND active_at_index)>0 AS definite,
    COUNTIF(agent IS NOT NULL AND (uncertain_timing OR (NOT standard AND active_at_index)))>0 AS possible,
    MIN(IF(standard AND sir='S' AND order_start>index_time AND order_start<order_stop
           AND order_start<=followup_horizon AND order_start<followup_end, order_start,NULL)) AS first_definite_pair_time,
    MIN(IF((sir='S' OR agent='UNRESOLVED_AMP')
           AND (NOT standard OR order_start IS NULL OR order_stop IS NULL OR order_stop<=order_start)
           AND earliest_possible_time<=followup_horizon AND earliest_possible_time<followup_end
           AND (order_stop IS NULL OR order_stop<=order_start OR earliest_possible_time<order_stop), earliest_possible_time,NULL)) AS first_possible_pair_time
  FROM order_windows
  GROUP BY subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel,agent,sir
),
patients AS (
  SELECT subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel,
    LOGICAL_OR(has_prescription_source) AS has_prescription_source, COUNTIF(definite) AS n_definite_agents,
    COUNTIF(definite AND sir='S') AS n_S, COUNTIF(definite AND sir='R') AS n_R,
    COUNTIF(NOT definite AND possible) AS n_possible_agents,
    COUNTIF(NOT definite AND possible AND COALESCE(sir,'')<>'R') AS n_possible_agents_without_definite_r,
    COUNTIF(NOT definite AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_agents_with_s_or_unresolved_amp,
    MIN(first_definite_pair_time) AS t_S, MIN(first_possible_pair_time) AS possible_pair_time
  FROM agents
  GROUP BY subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel
),
categories AS (
  SELECT p.*, CASE
    WHEN n_S>0 THEN 1
    WHEN NOT has_prescription_source THEN 5
    WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
    WHEN n_definite_agents=0 THEN 5
    WHEN n_R=n_definite_agents AND n_possible_agents_without_definite_r=0 THEN 2
    WHEN n_R=n_definite_agents OR n_possible_agents_with_s_or_unresolved_amp>0 THEN 5
    ELSE 3 END AS category
  FROM patients p
),
results AS (
  SELECT c.*, CASE
    WHEN category=1 THEN 'outside_followup_analysis'
    WHEN NOT stable_panel OR NOT COALESCE(valid_chronology,FALSE) THEN 'unevaluable'
    WHEN t_S IS NOT NULL THEN 'event'
    WHEN followup_end<=followup_horizon THEN followup_end_reason
    WHEN NOT has_prescription_source OR possible_pair_time IS NOT NULL THEN 'uncertain'
    ELSE 'no_event_by_24h' END AS outcome
  FROM categories c
),
study_groups AS (
  SELECT r.*, study_group,
    IF(outcome='event',DATETIME_DIFF(t_S,index_time,MICROSECOND)/3600000000.0,NULL) AS hours
  FROM results r
  CROSS JOIN UNNEST(['TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae')]) study_group
),
summary_statistics AS (
  SELECT g.*, PERCENTILE_CONT(hours,0.5) OVER(PARTITION BY study_group) AS median_hours
  FROM study_groups g
)
SELECT study_group, COUNT(*) AS index_patients, COUNTIF(category<>1) AS eligible_patients,
  COUNTIF(category=2) AS c2, COUNTIF(category=3) AS c3,
  COUNTIF(category=4) AS c4, COUNTIF(category=5) AS c5,
  COUNTIF(outcome='event') AS first_definite_pair_with_new_order,
  COUNTIF(outcome='no_event_by_24h') AS no_documented_s_pair_through_24h,
  COUNTIF(outcome='icu_exit') AS icu_exit_without_definite_event,
  COUNTIF(outcome='death') AS death_without_definite_event,
  COUNTIF(outcome='uncertain') AS uncertain_exposure_through_24h,
  COUNTIF(outcome='unevaluable') AS unevaluable_panel_or_chronology,
  COUNTIF(NOT stable_panel) AS unstable_panel_in_full_index_cohort,
  COUNTIF(outcome IN ('event','no_event_by_24h')) AS evaluable_patients,
  COUNTIF(outcome='event' AND possible_pair_time<t_S) AS events_with_an_earlier_possible_pair,
  COUNTIF(outcome IN ('icu_exit','death') AND (NOT has_prescription_source OR possible_pair_time IS NOT NULL))
    AS interrupted_followup_with_uncertain_exposure,
  ROUND(MIN(hours),2) AS hours_min, ROUND(MAX(median_hours),2) AS hours_median, ROUND(MAX(hours),2) AS hours_max,
  COUNTIF(category<>1)-COUNTIF(outcome IN
    ('event','no_event_by_24h','icu_exit','death','uncertain','unevaluable')) AS followup_balance_difference
FROM summary_statistics GROUP BY study_group
ORDER BY IF(study_group='TOTAL',0,1), study_group;
