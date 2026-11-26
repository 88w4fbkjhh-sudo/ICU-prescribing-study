cohort AS (
  SELECT p.subject_id, p.hadm_id, {{specimen_column}}p.organism_code, p.index_time,
    ARRAY(
      SELECT AS STRUCT r.test_code,
        IF(COUNT(DISTINCT r.sir)=1, MIN(r.sir), 'CONFLICT') AS sir
      FROM UNNEST(p.results) r
      WHERE r.test_update_time <= p.index_time
      GROUP BY r.test_code
    ) AS panel
  FROM earliest_events p
{{unique_earliest_isolate(patient_id="p.subject_id")}}
)
