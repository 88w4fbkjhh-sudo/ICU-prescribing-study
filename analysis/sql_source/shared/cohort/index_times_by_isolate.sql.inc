index_times AS (
  SELECT specimen_id, organism_code, isolate_number, {{first_direct_test_time}} AS index_time{{extra_columns}}
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
)
