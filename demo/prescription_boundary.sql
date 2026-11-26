DECLARE index_time TIME DEFAULT TIME '11:00:00';

WITH prescriptions AS (
  SELECT 'A' AS antibiotic, TIME '08:00:00' AS order_start, TIME '11:00:00' AS order_stop
  UNION ALL
  SELECT 'B', TIME '11:00:00', TIME '15:00:00'
  UNION ALL
  SELECT 'C', TIME '14:00:00', TIME '18:00:00'
)
SELECT
  antibiotic,
  order_start,
  order_stop,
  order_start <= index_time AND index_time <  order_stop AS active_under_q10_rule,
  order_start <= index_time AND index_time <= order_stop AS active_with_inclusive_stop
FROM prescriptions
ORDER BY order_start;
