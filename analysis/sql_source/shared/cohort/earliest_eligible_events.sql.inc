earliest_events AS (
  SELECT a.* FROM in_icu a
{{earliest_index_rank}}
)
