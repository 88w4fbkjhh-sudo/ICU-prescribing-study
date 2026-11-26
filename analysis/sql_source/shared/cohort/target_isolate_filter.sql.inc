  WHERE m.organism_code IN ({{ecoli_code}},{{kpneumoniae_code}}) AND m.isolate_number IS NOT NULL
    AND NOT REGEXP_CONTAINS(COALESCE(m.organism_name,''),
      {{negative_organism_pattern}})
