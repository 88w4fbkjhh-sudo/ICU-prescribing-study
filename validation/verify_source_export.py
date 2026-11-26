"""Compare the English replay table with the original author-run BigQuery export."""

import argparse
import csv
import hashlib
import io
from pathlib import Path

from import_replay import FIELDS, RAW_NAME, verified_tables


HERE = Path(__file__).resolve().parent
SOURCE_SHA256 = "acc9ff22d5f82efa5aba22200ed56d92cf9b1be54f479a6d8a4c0f9129dd2ba4"


def read_rows(raw):
    rows = csv.DictReader(io.StringIO(raw.decode("utf-8-sig"), newline=""), strict=True)
    if rows.fieldnames != FIELDS:
        raise ValueError("Unexpected replay header")
    return list(rows)


def index_rows(rows, labels):
    indexed = {}
    for row in rows:
        keys = [row["query_id"]]
        for field in ("row_key", "metric"):
            original = row[field]
            digest = hashlib.sha256(original.encode()).hexdigest()
            keys.append(labels.get(digest, original))
        key = tuple(keys)
        if key in indexed:
            raise ValueError(f"Duplicate comparison key: {key}")
        indexed[key] = tuple(row[field] for field in FIELDS[3:])
    return indexed


def verify(source, english):
    original = source.read_bytes()
    if hashlib.sha256(original).hexdigest() != SOURCE_SHA256:
        raise ValueError("Original file differs from the archived 26 November 2026 export")
    with (HERE / "source_label_hashes.csv").open(encoding="utf-8", newline="") as f:
        rows = list(csv.DictReader(f))
    labels = {r["original_label_sha256"]: r["english_label"] for r in rows}
    if len(labels) != len(rows):
        raise ValueError("Duplicate source label hash")
    converted = english.read_bytes()
    verified_tables(converted)
    source_index = index_rows(read_rows(original), labels)
    translated_index = index_rows(read_rows(converted), {})
    if source_index != translated_index:
        raise ValueError("Comparison keys, values, nulls, row counts or pass flags differ")
    print(f"Verified the original export digest and all {len(source_index)} translated comparisons.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original_export", type=Path)
    parser.add_argument("--english-export", type=Path, default=HERE.parent / "results" / RAW_NAME)
    args = parser.parse_args()
    try:
        verify(args.original_export, args.english_export)
    except (OSError, ValueError, csv.Error) as error:
        parser.exit(1, f"Source verification failed: {error}\n")
