CASE
{{indent}}WHEN {{s}}>0 THEN 1
{{indent}}WHEN NOT has_prescription_source THEN 5
{{indent}}WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
{{indent}}WHEN n_definite_agents=0 THEN 5
{{indent}}WHEN {{r}}=n_definite_agents AND {{possible_without_r}}=0 THEN 2
{{indent}}WHEN {{r}}=n_definite_agents OR {{possible_with_s_or_amp}}>0 THEN 5
{{indent}}ELSE 3{{before_end}}END AS category
