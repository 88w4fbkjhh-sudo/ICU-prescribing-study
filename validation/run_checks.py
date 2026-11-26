"""Run the offline SQL fixtures and verify archived BigQuery aggregates."""
from pathlib import Path
import sqlite3
import subprocess
import sys


def main():
    if sys.version_info < (3, 11) or sqlite3.sqlite_version_info < (3, 39):
        raise SystemExit("Use Python 3.11+ with SQLite 3.39+ in the standard Python sqlite3 module.")
    directory = Path(__file__).resolve().parent
    commands = [
        ["../analysis/build_queries.py", "--check"], ["test_build.py"],
        ["test_q06.py"], ["test_q06_temporal.py"], ["test_q07.py"], ["test_q08.py"],
        ["test_q09.py"], ["test_q10.py"], ["test_shared_rules.py"], ["test_replay.py"],
        ["import_replay.py", "--check"],
    ]
    for script, *arguments in commands:
        print("Running " + " ".join([script, *arguments]), flush=True)
        # Keep each fixture independent and ensure assertions are enabled.
        result = subprocess.run([sys.executable, "-E", "-B", str(directory / script), *arguments])
        if result.returncode:
            raise SystemExit(result.returncode)
    print("All offline checks passed.")


if __name__ == "__main__":
    main()
