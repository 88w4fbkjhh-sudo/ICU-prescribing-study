#standardSQL
-- Q09. Assess the robustness of the IV–S outcome at the index time using the index cohort as the reference denominator.
-- Assess specimen composition after selecting the index isolate. Scenarios 5 and 6 are hypothetical.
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
organisms AS (
  SELECT specimen_id, organism_code, organism_name FROM micro
  WHERE (organism_code IS NOT NULL OR organism_name IS NOT NULL) AND COALESCE(organism_code,-1)<>90856
    AND NOT REGEXP_CONTAINS(COALESCE(organism_name,''),
      '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
),
specimen_composition AS (
  SELECT specimen_id, COUNT(DISTINCT organism_code) AS n_organism_codes,
    ARRAY_AGG(DISTINCT IF(organism_code IS NULL,organism_name,NULL) IGNORE NULLS) AS organism_names_without_code
  FROM organisms GROUP BY specimen_id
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
    ANY_VALUE(z.results) AS results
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
  SELECT p.subject_id, p.hadm_id, p.specimen_id, p.organism_code, p.index_time,
    ARRAY(
      SELECT AS STRUCT r.test_code,
        IF(COUNT(DISTINCT r.sir)=1, MIN(r.sir), 'CONFLICT') AS sir
      FROM UNNEST(p.results) r
      WHERE r.test_update_time <= p.index_time
      GROUP BY r.test_code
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
prescription_rows AS (
  SELECT c.subject_id, c.organism_code, c.index_time, c.panel, p.subject_id IS NOT NULL AS has_prescription_row,
    p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS formulary_code,
    UPPER(TRIM(p.route)) AS route_code, UPPER(TRIM(p.drug_type)) AS order_type,
    UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
order_selection AS (
  SELECT l.subject_id, l.organism_code, l.has_prescription_row, d.ast_code,
    CASE WHEN d.agent IS NOT NULL THEN d.agent
         WHEN l.drug_name='AMP' AND l.formulary_code='AMP' AND l.order_type='BASE' AND l.route_code='IV'
           THEN 'UNRESOLVED_AMP' END AS agent,
    COALESCE(d.is_standard AND l.route_code<>'PB',FALSE) AS standard,
    l.order_start<=l.index_time AND l.index_time<l.order_stop AS covers_index,
    (l.order_start IS NULL AND (l.order_stop IS NULL OR l.order_stop>l.index_time))
      OR (l.order_start<=l.index_time AND (l.order_stop IS NULL OR l.order_stop<=l.order_start)) AS could_cover_index,
    (SELECT r.sir FROM UNNEST(l.panel) r WHERE r.test_code=d.ast_code) AS sir
  FROM prescription_rows l LEFT JOIN catalog d
    ON l.formulary_code=d.product_code AND l.order_type='MAIN'
    AND l.route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
pairs AS (
  -- The row with a NULL agent retains whether the admission has any prescription records.
  SELECT subject_id, organism_code, agent, ast_code, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(agent IS NOT NULL AND standard AND covers_index) AS n_definite_order_rows,
    COUNTIF(agent IS NOT NULL AND (could_cover_index OR (NOT standard AND covers_index)))>0 AS possible
  FROM order_selection
  GROUP BY subject_id, organism_code, agent, ast_code, sir
),
-- Patient-level classification
per_patient AS (
  SELECT subject_id, LOGICAL_OR(has_prescription_source) AS has_prescription_source,
    COUNTIF(n_definite_order_rows>0) AS n_definite_agents,
    COUNTIF(n_definite_order_rows=0 AND possible) AS n_possible_agents,
    COUNTIF(n_definite_order_rows>0 AND sir='S') AS n_s,
    COUNTIF(n_definite_order_rows>0 AND sir='R') AS n_r,
    COUNTIF(n_definite_order_rows=0 AND possible AND sir='S')>0 AS possible_s,
    COUNTIF(n_definite_order_rows=0 AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_s_or_unresolved_amp,
    COUNTIF(n_definite_order_rows=0 AND possible AND COALESCE(sir,'')<>'R') AS n_possible_without_definite_r
  FROM pairs GROUP BY subject_id
),
classification AS (
  SELECT p.*, CASE
    WHEN n_s>0 THEN 1
    WHEN NOT has_prescription_source THEN 5
    WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
    WHEN n_definite_agents=0 THEN 5
    WHEN n_r=n_definite_agents AND n_possible_without_definite_r=0 THEN 2
    WHEN n_r=n_definite_agents OR n_possible_s_or_unresolved_amp>0 THEN 5
    ELSE 3 END AS category
  FROM per_patient p
),
assessment AS (
  SELECT c.*, CASE
    WHEN d.n_organism_codes>1 THEN 'multiple_organism_codes'
    WHEN d.n_organism_codes=1 AND NOT EXISTS (
      SELECT 1 FROM UNNEST(d.organism_names_without_code) organism_name
      WHERE organism_name<>CASE i.organism_code WHEN 80002 THEN 'ESCHERICHIA COLI'
                             WHEN 80004 THEN 'KLEBSIELLA PNEUMONIAE' END
    ) THEN 'mono'
    ELSE 'uncertain_composition' END AS specimen_type
  FROM classification c JOIN cohort i USING(subject_id)
  LEFT JOIN specimen_composition d ON d.specimen_id=i.specimen_id
),
counts_by_analysis AS (
  SELECT COUNT(*) AS n, COUNTIF(category=1) AS s,
    COUNTIF(specimen_type='mono') AS mono,
    COUNTIF(specimen_type='mono' AND category=1) AS s_mono,
    COUNTIF(specimen_type='multiple_organism_codes') AS multiple, COUNTIF(specimen_type='uncertain_composition') AS uncertain_specimens,
    COUNTIF(has_prescription_source AND n_possible_agents=0) AS source_without_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND category=1) AS s_source_no_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND n_definite_agents>0) AS definite_iv_no_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND n_definite_agents>0 AND category=1) AS s_definite_iv_no_additional_possible_agents,
    COUNTIF(category=1 OR possible_s) AS s_including_possible_orders,
    COUNTIF(category IN (1,3,5)) AS extreme_upper_bound
  FROM assessment
)
SELECT r.analysis, r.with_s, r.denominator,
  ROUND(100*SAFE_DIVIDE(r.with_s,r.denominator),1) AS percent,
  ROUND(100*(SAFE_DIVIDE(r.with_s,r.denominator)-SAFE_DIVIDE(a.s,a.n)),1) AS difference_vs_primary_pp,
  IF(r.sort_order=2,a.multiple,NULL) AS excluded_specimens_with_multiple_organism_codes,
  IF(r.sort_order=2,a.uncertain_specimens,NULL) AS excluded_specimens_with_uncertain_composition
FROM counts_by_analysis a CROSS JOIN UNNEST([
  STRUCT(1 AS sort_order,'primary_lower_bound' AS analysis,a.s AS with_s,a.n AS denominator),
  STRUCT(2,'monomicrobial_specimens_only',a.s_mono,a.mono),
  STRUCT(3,'prescription_source_without_additional_possible_agents',a.s_source_no_additional_possible_agents,a.source_without_additional_possible_agents),
  STRUCT(4,'definite_iv_without_additional_possible_agents',a.s_definite_iv_no_additional_possible_agents,a.definite_iv_no_additional_possible_agents),
  STRUCT(5,'possible_orders_with_direct_s',a.s_including_possible_orders,a.n),
  STRUCT(6,'extreme_scenario_all_c3_and_c5_positive',a.extreme_upper_bound,a.n)
]) r ORDER BY r.sort_order;
