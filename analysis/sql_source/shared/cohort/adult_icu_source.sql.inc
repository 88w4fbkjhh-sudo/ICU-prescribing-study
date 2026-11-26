  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p USING (subject_id)
  WHERE p.anchor_age + EXTRACT(YEAR FROM i.intime) - p.anchor_year >= 18
