  SELECT micro_specimen_id AS specimen_id, subject_id, hadm_id, charttime, storetime,
    org_itemid AS organism_code, isolate_num AS isolate_number, NULLIF(UPPER(TRIM(org_name)), '') AS organism_name,
