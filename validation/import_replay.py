"""Check a BigQuery replay export and reconstruct the four observed aggregate tables."""

import argparse
import csv
from decimal import Decimal, InvalidOperation
import io
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from build_replay import QUERIES

RAW_NAME = "Q06_Q09_replay_observed.csv"
FIELDS = "query_id row_key metric observed_value expected_value observed_rows passed".split()
KEY_COLUMNS = {"Q06": ["study_group"], "Q07": ["category", "primary_reason"],
               "Q08": ["study_group"], "Q09": ["analysis"]}


def number(value):
    if value == "":
        return None
    try:
        parsed = Decimal(value)
    except InvalidOperation as error:
        raise ValueError(f"Invalid number: {value!r}") from error
    if not parsed.is_finite():
        raise ValueError(f"Nonfinite number: {value!r}")
    return parsed


def verified_tables(raw):
    references = {}
    for filename, _, metrics, rows in QUERIES:
        for key, values in rows:
            for metric, token in zip(metrics.split(), values.split(), strict=True):
                references[filename[:3], key, metric] = None if token == "null" else Decimal(token)
    observed = {}
    reader = csv.DictReader(io.StringIO(raw.decode("utf-8-sig"), newline=""), strict=True)
    if reader.fieldnames != FIELDS:
        raise ValueError("Unexpected BigQuery export columns")
    for row in reader:
        if None in row or None in row.values():
            raise ValueError(f"Malformed export at line {reader.line_num}")
        key = row["query_id"], row["row_key"], row["metric"]
        if key in observed or key not in references:
            raise ValueError(f"Duplicate or unknown key: {key}")
        if row["observed_rows"] != "1" or row["passed"].lower() != "true":
            raise ValueError(f"Replay control failed: {key}")
        if not (number(row["observed_value"]) == number(row["expected_value"]) == references[key]):
            raise ValueError(f"Value mismatch: {key}")
        observed[key] = row["observed_value"]
    if references.keys() != observed.keys():
        raise ValueError(f"Missing {len(references.keys() - observed.keys())} comparison(s)")

    tables = {}
    for filename, _, metrics, rows in QUERIES:
        query = filename[:3]
        columns = metrics.split()
        stream = io.StringIO(newline="")
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(KEY_COLUMNS[query] + columns)
        for key, _ in rows:
            labels = key.split(" / ", 1) if query == "Q07" else [key]
            writer.writerow(labels + [observed[query, key, metric] for metric in columns])
        tables[f"{query}_observed.csv"] = stream.getvalue().encode("utf-8")
    tables[RAW_NAME] = raw
    return tables


def main():
    default_dir = Path(__file__).resolve().parents[1] / "results"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", nargs="?", type=Path)
    parser.add_argument("--results-dir", type=Path, default=default_dir)
    parser.add_argument("--check", action="store_true", help="verify existing files without writing")
    args = parser.parse_args()
    try:
        source = args.export or args.results_dir / RAW_NAME
        tables = verified_tables(source.read_bytes())
        if args.check:
            for name, data in tables.items():
                if (args.results_dir / name).read_bytes() != data:
                    raise ValueError(f"Archived file differs from the verified result: {name}")
        else:
            args.results_dir.mkdir(parents=True, exist_ok=True)
            with TemporaryDirectory(dir=args.results_dir) as staging:
                for name, data in tables.items():
                    (Path(staging) / name).write_bytes(data)
                for name in tables:
                    os.replace(Path(staging) / name, args.results_dir / name)
    except (OSError, ValueError, csv.Error) as error:
        parser.exit(1, f"Replay import failed: {error}\n")
    print("Verified 260 cells and 20 aggregate rows across Q06-Q09.")


if __name__ == "__main__":
    main()
