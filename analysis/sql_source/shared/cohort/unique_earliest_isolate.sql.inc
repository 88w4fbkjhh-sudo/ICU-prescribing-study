  QUALIFY COUNT(*) OVER (PARTITION BY {{patient_id}})=1
