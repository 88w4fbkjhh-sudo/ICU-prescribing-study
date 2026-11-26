"""Compare the v1.2 source-run evidence against the bundled aggregate reference."""

import csv
from collections import Counter
from pathlib import Path


HERE = Path(__file__).resolve().parent
RESULTS = HERE.parents[1] / "results"


def read_table(path, key_fields):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        rows = {}
        for row in reader:
            key = tuple(row[field] for field in key_fields)
            if key in rows:
                raise ValueError(f"Repeated key in {path.name}: {key}")
            rows[key] = row
        return reader.fieldnames, rows


def compare(run, reference, key_fields):
    fields, rows = read_table(HERE / run, key_fields)
    expected_fields, expected = read_table(RESULTS / reference, key_fields)
    if fields != expected_fields or rows != expected:
        raise ValueError(f"{run} differs from {reference}")
    return list(rows.values())


def main():
    replay = compare("Q06_Q09_v1.2_bigquery.csv", "Q06_Q09_replay_observed.csv",
                     ("query_id", "row_key", "metric"))
    expected_counts = {"Q06": 84, "Q07": 80, "Q08": 60, "Q09": 36}
    if Counter(row["query_id"] for row in replay) != expected_counts:
        raise ValueError("Unexpected number of comparison keys")
    for row in replay:
        if (row["observed_rows"] != "1" or row["passed"] != "true"
                or row["observed_value"] != row["expected_value"]):
            raise ValueError(f"Failed replay check: {row}")
    q10 = compare("Q10_v1.2_reported.csv", "Q10_observed.csv", ("study_group",))
    if len(q10) != 3 or any(row["check_passed"] != "true" for row in q10):
        raise ValueError("Expected three passing Q10 group controls")
    print("v1.2 revalidation: 260 unique replay comparisons and all three Q10 rows match.")


if __name__ == "__main__":
    main()
