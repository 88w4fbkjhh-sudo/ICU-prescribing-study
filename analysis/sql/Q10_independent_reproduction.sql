#standardSQL
-- Q10. Independently reproduce the IV–S match at the index time and the analysis restricted to monomicrobial specimens.
WITH test_dictionary AS (
  SELECT * FROM UNNEST([
    STRUCT(90022 AS test_id, 'AMPICILLIN/SULBACTAM' AS test_label, 'UNAS1.5I UNAS3I' AS formulary_codes),
    STRUCT(90028, 'CEFEPIME', 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I'),
    STRUCT(90017, 'CEFTAZIDIME', 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP'),
    STRUCT(90018, 'CEFTRIAXONE', 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F'),
    STRUCT(90019, 'CIPROFLOXACIN', 'CIPR200PM CIPR400PM CIPRO400I'),
    STRUCT(90012, 'GENTAMICIN', 'GENT100PM GENT120FD GENT60PM GENT80I'),
    STRUCT(90013, 'TOBRAMYCIN', 'TOBR80I'),
    STRUCT(90005, 'CEFAZOLIN', 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100'),
    STRUCT(90008, 'TRIMETHOPRIM/SULFA', 'BACT10I'),
    STRUCT(90029, 'MEROPENEM', 'MERO1000I MERO1I MERO500I'),
    STRUCT(90026, 'PIPERACILLIN/TAZO', 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB'),
    STRUCT(90004, 'AMPICILLIN', 'AMP1I'),
    STRUCT(90014, 'AMIKACIN', 'AMIK500'),
    STRUCT(90023, 'CEFUROXIME', ''),
    STRUCT(90021, 'PIPERACILLIN', ''),
    STRUCT(90011, 'TETRACYCLINE', ''),
    STRUCT(90957, 'ERTAPENEM', 'ERTA1I'),
    STRUCT(90020, 'IMIPENEM', ''),
    STRUCT(90949, 'FOSFOMYCIN', ''),
    STRUCT(90025, 'LEVOFLOXACIN', 'LEVO250PM LEVO500PM LEVO750 LEVO750PM')
  ])
), micro AS (
  SELECT micro_specimen_id AS specimen_id, subject_id, hadm_id, charttime, storetime, isolate_num AS isolate_number,
    org_itemid AS organism_code, NULLIF(UPPER(TRIM(org_name)),'') AS organism_name, ab_itemid AS test_id,
    UPPER(TRIM(ab_name)) AS test_label, UPPER(TRIM(interpretation)) AS sir
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid=70012 AND micro_specimen_id IS NOT NULL
), specimens AS (
  SELECT m.specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id
  FROM micro AS m
  GROUP BY m.specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1
     AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
), organisms AS (
  SELECT * FROM micro
  WHERE COALESCE(organism_code,-1)<>90856 AND (organism_code IS NOT NULL OR organism_name IS NOT NULL)
    AND NOT REGEXP_CONTAINS(COALESCE(organism_name,''),'^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
), isolates AS (
  SELECT specimen_id,organism_code,isolate_number,MIN(organism_name) AS index_organism_name FROM organisms
  WHERE organism_code IN (80002,80004) AND isolate_number IS NOT NULL GROUP BY specimen_id,organism_code,isolate_number
  HAVING MIN(organism_name)=MAX(organism_name) AND MIN(organism_name)=IF(organism_code=80002,'ESCHERICHIA COLI','KLEBSIELLA PNEUMONIAE')
), tests AS (
  SELECT m.specimen_id,m.organism_code,m.isolate_number,m.test_id,m.sir,m.storetime AS t_lab
  FROM organisms m JOIN isolates USING(specimen_id,organism_code,isolate_number) JOIN test_dictionary USING(test_id,test_label)
  WHERE m.sir IN ('S','I','R') AND m.storetime>=m.charttime
), index_times AS (
  SELECT specimen_id,organism_code,isolate_number,MIN(t_lab) AS index_time FROM tests GROUP BY specimen_id,organism_code,isolate_number
), eligible_events AS (
  SELECT p.subject_id,p.hadm_id,r.specimen_id,r.organism_code,r.isolate_number,r.index_time
  FROM index_times r JOIN specimens p USING(specimen_id)
  JOIN `physionet-data.mimiciv_3_1_icu.icustays` i USING(subject_id,hadm_id)
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` a ON a.subject_id=p.subject_id
  WHERE a.anchor_age+EXTRACT(YEAR FROM i.intime)-a.anchor_year>=18
    AND i.intime<=r.index_time AND (r.index_time<i.outtime OR i.outtime IS NULL)
  GROUP BY p.subject_id,p.hadm_id,r.specimen_id,r.organism_code,r.isolate_number,r.index_time
  HAVING COUNT(DISTINCT i.stay_id)=1 AND COUNTIF(i.outtime IS NOT NULL)>0
), earliest_events AS (
  SELECT e.* FROM eligible_events e
  QUALIFY index_time=MIN(index_time) OVER(PARTITION BY subject_id)
), cohort AS (
  SELECT p.* FROM earliest_events p QUALIFY COUNT(*) OVER(PARTITION BY subject_id)=1
), direct_s AS (
  SELECT c.subject_id,c.hadm_id,c.index_time,t.test_id
  FROM cohort c JOIN tests t USING(specimen_id,organism_code,isolate_number)
  WHERE t.t_lab=c.index_time GROUP BY c.subject_id,c.hadm_id,c.index_time,t.test_id
  HAVING MIN(t.sir)='S' AND MAX(t.sir)='S'
), pairs_s AS (
  SELECT DISTINCT s.subject_id
  FROM direct_s s JOIN test_dictionary d USING(test_id)
  CROSS JOIN UNNEST(SPLIT(d.formulary_codes,' ')) product_code
  JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=s.subject_id AND p.hadm_id=s.hadm_id AND UPPER(TRIM(p.formulary_drug_cd))=product_code
  WHERE product_code<>'' AND UPPER(TRIM(p.drug_type))='MAIN' AND UPPER(TRIM(p.route)) IN ('IV','IV BOLUS','IV DRIP')
    AND p.starttime<=s.index_time AND s.index_time<p.stoptime
), specimen_composition AS (
  SELECT c.specimen_id,c.organism_code, COUNT(DISTINCT o.organism_code) AS n_organism_codes,
    COUNTIF(o.organism_code IS NULL AND o.organism_name<>IF(c.organism_code=80002,'ESCHERICHIA COLI','KLEBSIELLA PNEUMONIAE')) AS uncertain_organism_names
  FROM cohort c LEFT JOIN organisms o ON o.specimen_id=c.specimen_id GROUP BY c.specimen_id,c.organism_code
), cases AS (
  SELECT c.subject_id,c.organism_code,s.subject_id IS NOT NULL AS with_s,
    CASE WHEN b.n_organism_codes>1 THEN 'multiple_organism_codes' WHEN b.n_organism_codes=1 AND b.uncertain_organism_names=0 THEN 'mono'
         ELSE 'uncertain_composition' END AS specimen_composition
  FROM cohort c JOIN specimen_composition b USING(specimen_id,organism_code) LEFT JOIN pairs_s s USING(subject_id)
), observed_counts AS (
  SELECT IF(GROUPING(organism_code)=1,'TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae')) AS study_group,
    COUNT(*) AS n, COUNTIF(with_s) AS with_s, COUNT(*)-COUNT(DISTINCT subject_id) AS duplicate_patients,
    COUNTIF(specimen_composition='mono') AS n_mono, COUNTIF(specimen_composition='mono' AND with_s) AS s_mono,
    COUNTIF(specimen_composition='multiple_organism_codes') AS n_multiple, COUNTIF(specimen_composition='multiple_organism_codes' AND with_s) AS s_multiple,
    COUNTIF(specimen_composition='uncertain_composition') AS n_uncertain_specimens
  FROM cases GROUP BY GROUPING SETS ((),(organism_code))
), expected_counts AS (
  SELECT * FROM UNNEST([STRUCT('TOTAL' AS study_group,162 AS ref_n,140 AS ref_s),
                        STRUCT('E. coli',106,94), STRUCT('K. pneumoniae',56,46)])
)
SELECT a.study_group,o.* EXCEPT(study_group),a.ref_n,a.ref_s,
  COALESCE(o.n=a.ref_n AND o.with_s=a.ref_s AND o.duplicate_patients=0 AND o.n_uncertain_specimens=0
    AND o.n=o.n_mono+o.n_multiple AND o.with_s=o.s_mono+o.s_multiple
    AND (a.study_group<>'TOTAL' OR (o.n_mono=145 AND o.s_mono=125 AND o.n_multiple=17 AND o.s_multiple=15)),
    FALSE) AS check_passed
FROM expected_counts a LEFT JOIN observed_counts o USING(study_group)
ORDER BY IF(a.study_group='TOTAL',0,1),a.study_group;
