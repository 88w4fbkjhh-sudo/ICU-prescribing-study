in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time{{extra_columns}}
  FROM index_times z JOIN specimens b USING (specimen_id)
  JOIN adult_icu_stays i ON i.subject_id=b.subject_id AND i.hadm_id=b.hadm_id
    AND {{candidate_icu_window(time="z.index_time")}}
  GROUP BY b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time
  HAVING COUNT(DISTINCT i.stay_id)=1 AND COUNTIF(i.outtime IS NOT NULL)>0
)
