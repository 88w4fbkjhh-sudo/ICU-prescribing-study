"""Check replay reconstruction and exercise the final comparison using synthetic observations."""
from pathlib import Path
import sqlite3

from build_replay import QUERIES, build


def verify():
    validation = Path(__file__).resolve().parent
    sources = validation.parent / "analysis" / "sql"
    sql = (validation / "Q06_Q09_aggregate_replay.sql").read_bytes()
    assert sql == build(sources).encode(), "Rebuild the replay from the released SQL"
    text = sql.decode()
    assert text.count("CREATE TEMP TABLE replay_Q") == 4 and text.count("#standardSQL") == 1
    reference = []
    for filename, _, fields, rows in QUERIES:
        source = (sources / filename).read_text(encoding="utf-8-sig")
        assert source.removeprefix("#standardSQL").strip() in text, filename
        for key, values in rows:
            for metric, value in zip(fields.split(), values.split(), strict=True):
                reference.append((filename[:3], key, metric, None if value == "null" else value))

    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.create_function("IF", 3, lambda condition, yes, no: yes if condition else no)
    for table, field in [("observations", "observed_value"), ("reference_values", "expected_value")]:
        db.execute(f"CREATE TABLE {table} (query_id TEXT, row_key TEXT, metric TEXT, {field} NUMERIC)")
        db.executemany(f"INSERT INTO {table} VALUES (?,?,?,?)", reference)
    comparison = "WITH counts AS (" + text.split("counts AS (", 1)[1]
    checks = db.execute(comparison).fetchall()
    assert len(checks) == 260 and all(row["passed"] == 1 for row in checks)
    db.execute("DELETE FROM observations WHERE query_id='Q09' AND row_key='primary_lower_bound'")
    db.execute("""INSERT INTO observations SELECT * FROM observations
                  WHERE query_id='Q07' AND row_key='2 / no_patients'""")
    db.execute("""UPDATE observations SET observed_value=0 WHERE query_id='Q09'
                  AND metric IN ('excluded_specimens_with_multiple_organism_codes', 'excluded_specimens_with_uncertain_composition') AND row_key='possible_orders_with_direct_s'""")
    db.execute("""UPDATE observations SET observed_value=149 WHERE query_id='Q06'
                  AND row_key='TOTAL' AND metric='patients_with_definite_iv'""")
    db.execute("INSERT INTO observations VALUES ('Q07','unexpected','patients',4)")
    errors = [row for row in db.execute(comparison) if row["passed"] != 1]
    assert len(errors) == 20 and all(row["passed"] == 0 for row in errors)
    assert sum(row["observed_rows"] == 0 for row in errors) == 6
    assert sum(row["observed_rows"] == 2 for row in errors) == 10
    assert sum(row["observed_rows"] == 1 for row in errors) == 4
    print("Replay PASS: deterministic build, 260 matching cells and 20 deliberately altered cells detected.")


if __name__ == "__main__":
    verify()
