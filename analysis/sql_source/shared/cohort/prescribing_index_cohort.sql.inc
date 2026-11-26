{{adult_icu_stays}},
{{index_microbiology}},
{{eligible_direct_tests}},
{{index_times_by_isolate(extra_columns="")}},
{{assign_index_to_icu(extra_columns="")}},
{{earliest_eligible_events}},
cohort AS (
  SELECT subject_id, hadm_id, index_time FROM earliest_events
{{unique_earliest_isolate(patient_id="subject_id")}}
)
