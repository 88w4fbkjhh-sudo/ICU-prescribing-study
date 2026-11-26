"""Exercise the query builder as a CLI in isolated project copies."""
import csv
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from test_shared_rules import formulary_map


ROOT = Path(__file__).resolve().parents[1]
REPLAY = Path("validation/Q06_Q09_aggregate_replay.sql")
FORMULARY = Path("analysis/dictionaries/iv_formulary.csv")
AST_STAGES = {"Q03b", "Q04", "Q05", "Q06", "Q07", "Q08", "Q09"}
IV_STAGES = {"Q05", "Q06", "Q07", "Q08", "Q09"}


class BuildQueries(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "project"
        shutil.copytree(ROOT / "analysis", self.root / "analysis", ignore=shutil.ignore_patterns("__pycache__"))
        (self.root / "validation").mkdir()
        for name in ["validation/build_replay.py", REPLAY]:
            shutil.copyfile(ROOT / name, self.root / name)
        self.queries = {p.stem.split("_")[0]: p for p in (self.root / "analysis/sql").glob("Q*.sql")}
        self.assertEqual(set(self.queries), {"Q01", "Q02", "Q03a", *AST_STAGES, "Q10"})
        self.output_files = sorted((self.root / "analysis/sql").rglob("*.sql")) + [self.root / REPLAY, self.root / FORMULARY]
        self.assertIn(self.root / "analysis/sql/pilot/antibiotic_feasibility_48h.sql", self.output_files)

    def build(self, *options, success=True):
        result = subprocess.run(
            [sys.executable, "-B", str(self.root / "analysis/build_queries.py"),
             "--project-root", str(self.root), *options],
            cwd=self.root.parent, capture_output=True, text=True,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def contents(self):
        return {path: path.read_bytes() for path in self.output_files}

    def assert_unchanged(self, expected):
        changed = [str(path.relative_to(self.root)) for path, content in expected.items()
                   if not path.is_file() or path.read_bytes() != content]
        self.assertEqual(changed, [])

    def edit_dictionary(self, filename, key, original, field, replacement):
        path = self.root / "analysis/dictionaries" / filename
        with path.open(encoding="utf-8-sig", newline="") as source:
            table = list(csv.DictReader(source))
        row, = [row for row in table if row[key] == original]
        row[field] = replacement
        with path.open("w", encoding="utf-8", newline="") as output:
            writer = csv.DictWriter(output, fieldnames=table[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(table)

    def assert_updated_files(self, before, expected_stages, *, formulary=False):
        after = self.contents()
        expected = {self.queries[stage] for stage in expected_stages} | {self.root / REPLAY}
        if formulary:
            expected.add(self.root / FORMULARY)
        self.assertEqual({path for path in before if before[path] != after[path]}, expected)
        return after

    def test_dictionary_changes_reach_consumers_and_replay(self):
        before = self.contents()
        self.edit_dictionary("ast_tests.csv", "direct_ast_code", "90028", "normalised_laboratory_label", "CEFEPIMETEST")
        self.edit_dictionary("iv_products.csv", "formulary_code", "AMIK500", "formulary_code", "AMIKTEST500")
        self.build("--check", success=False)
        self.assert_unchanged(before)
        self.build()
        after = self.assert_updated_files(before, AST_STAGES | IV_STAGES, formulary=True)
        self.assertIn(b"AMIKTEST500,AMIKACIN,90014,standard", after[self.root / FORMULARY])
        self.assertNotIn(b"AMIK500", after[self.root / FORMULARY])
        for stage, path in self.queries.items():
            with self.subTest(stage=stage):
                self.assertEqual(after[path].count(b"90028 CEFEPIMETEST"), int(stage in AST_STAGES))
                self.assertEqual(after[path].count(b"AMIKTEST500"), int(stage in IV_STAGES))
                if stage in AST_STAGES:
                    self.assertNotIn(b"'90028 CEFEPIME'", after[path])
                if stage in IV_STAGES:
                    self.assertNotIn(b"AMIK500", after[path])
        replay = after[self.root / REPLAY]
        self.assertEqual(replay.count(b"90028 CEFEPIMETEST"), 4)
        self.assertEqual(replay.count(b"AMIKTEST500"), 4)
        self.build("--check")
        self.build()
        self.assert_unchanged(after)

    def test_agent_link_applies_to_every_product_for_that_agent(self):
        self.edit_dictionary("iv_agents.csv", "molecule", "AMIKACIN", "direct_ast_code", "")
        before = self.contents()
        self.build()
        after = self.assert_updated_files(before, IV_STAGES, formulary=True)
        with (self.root / FORMULARY).open(encoding="utf-8-sig", newline="") as file:
            amikacin = {row["formulary_code"]: row["direct_ast_code"] for row in csv.DictReader(file)
                        if row["molecule"] == "AMIKACIN"}
        self.assertEqual(amikacin, {"AMIK500": "", "AMIKDBRX": ""})
        for stage in IV_STAGES:
            catalog = formulary_map(after[self.queries[stage]].decode(), stage)
            self.assertEqual({code: ast for code, (agent, ast, _) in catalog.items() if agent == "AMIKACIN"},
                             amikacin, stage)

    def test_target_species_name_reaches_every_laboratory_name_check(self):
        old = b"'ESCHERICHIA COLI'"
        new = b"'ESCHERICHIA COLI (TEST)'"
        before = self.contents()
        self.edit_dictionary("target_species.csv", "species_key", "ecoli", "laboratory_label", "ESCHERICHIA COLI (TEST)")
        self.build()
        stages = self.queries.keys() - {"Q01", "Q10"}
        after = self.assert_updated_files(before, stages)
        for stage in stages:
            path = self.queries[stage]
            self.assertEqual(before[path].count(old), 2 if stage == "Q09" else 1, stage)
            self.assertEqual(after[path], before[path].replace(old, new), stage)
        replay = self.root / REPLAY
        self.assertEqual(before[replay].count(old), 5)
        self.assertEqual(after[replay], before[replay].replace(old, new))

    def test_stale_or_missing_outputs_are_detected_and_restored(self):
        before = self.contents()
        self.queries["Q01"].write_text("-- stale\n", encoding="utf-8")
        (self.root / REPLAY).unlink()
        self.build("--check", success=False)
        self.assertEqual(self.queries["Q01"].read_text(encoding="utf-8"), "-- stale\n")
        self.assertFalse((self.root / REPLAY).exists())
        self.build()
        self.assert_unchanged(before)

    def test_generated_formulary_is_checked_and_rebuilt_from_the_sources(self):
        before = self.contents()
        path = self.root / FORMULARY
        path.write_bytes(before[path].replace(b"AMIK500,", b"UNSOURCEDCODE,", 1))
        self.assertNotEqual(path.read_bytes(), before[path])
        stale = self.contents()
        self.assertIn(path.name, self.build("--check", success=False))
        self.assert_unchanged(stale)
        self.build()
        self.assert_unchanged(before)

    def check_rule_change(self, filename, branch, changed, stages):
        rule = self.root / "analysis/sql_source/shared" / filename
        original = rule.read_text(encoding="utf-8")
        self.assertEqual(original.count(branch), 1)
        rule.write_text(original.replace(branch, changed), encoding="utf-8")
        before = self.contents()
        self.build()
        after = self.assert_updated_files(before, stages)
        marker = changed.encode()
        for stage in stages:
            self.assertEqual(after[self.queries[stage]].count(marker), 1, stage)
        self.assertEqual(after[self.root / REPLAY].count(marker), 4)

    def test_classification_rule_reaches_each_consumer(self):
        self.check_rule_change("patient_category.sql.inc", "THEN 1",
                               "THEN 11 /* shared classification test */", {"Q06", "Q07", "Q08", "Q09"})

    def test_adult_age_rule_reaches_each_generated_stage(self):
        self.check_rule_change("cohort/adult_icu_source.sql.inc", ">= 18",
                               ">= 21 /* shared adult age test */", self.queries.keys() - {"Q10"})

    def test_unresolved_token_fails_before_writing(self):
        template = self.root / "analysis/sql_source/Q09_sensitivity_analyses.sql.in"
        with template.open("a", encoding="utf-8") as output:
            output.write("\n{{undefined_build_test_token}}\n")
        self.queries["Q01"].write_text("-- stale before a late template error\n", encoding="utf-8")
        before = self.contents()
        message = self.build(success=False)
        self.assertIn("undefined_build_test_token", message)
        self.assert_unchanged(before)

    def test_duplicate_dictionary_keys_fail_before_writing(self):
        for name in ("ast_tests.csv", "iv_products.csv", "iv_agents.csv"):
            with self.subTest(dictionary=name):
                path = self.root / "analysis/dictionaries" / name
                original = path.read_bytes()
                lines = original.splitlines()
                path.write_bytes(b"\n".join([*lines, lines[1], b""]))
                # A stale early output must survive invalid input anywhere in the project.
                self.queries["Q01"].write_text("-- stale before invalid input\n", encoding="utf-8")
                before = self.contents()
                self.assertIn("duplicate", self.build(success=False).lower())
                self.assert_unchanged(before)
                path.write_bytes(original)


if __name__ == "__main__":
    unittest.main()
