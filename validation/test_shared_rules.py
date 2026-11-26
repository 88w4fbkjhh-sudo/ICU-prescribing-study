"""Compare frozen Q06–Q09 cohort bodies and both SQL catalog layouts with their CSVs."""
import csv
import re
import unittest
from collections import Counter
from pathlib import Path

ANALYSIS = Path(__file__).resolve().parents[1] / "analysis"
STAGES = ("Q06", "Q07", "Q08", "Q09")
COHORT = ("adult_icu_stays", "micro", "specimens", "target_rows", "direct_tests", "index_times", "earliest_events")
STRUCT = re.compile(
    r"STRUCT\('([^']+)'(?: AS agent)?,\s*(\d+|CAST\(NULL AS INT64\))"
    r"(?: AS ast_code)?,\s*'([^']*)'(?: AS (?:order_mode|standard_codes))?,\s*"
    r"'([^']*)'(?: AS (?:product_codes|special_codes))?\),?"
)


def insert(mapping, key, value):
    if key in mapping:
        raise ValueError(f"duplicate key {key}")
    mapping[key] = value


def dictionary(name, fields):
    mapping = {}
    with (ANALYSIS / "dictionaries" / name).open(encoding="utf-8-sig", newline="") as stream:
        table = csv.DictReader(stream)
        if tuple(table.fieldnames or ()) != fields:
            raise ValueError(f"{name}: unexpected headers {table.fieldnames}")
        for row in table:
            insert(mapping, row[fields[0]], tuple(row[field] for field in fields[1:]))
    return mapping


def block(sql, name):
    pattern = rf"^(?:WITH )?{name} AS \(\r?\n(?P<body>.*?)^\),?\r?$"
    matches = list(re.finditer(pattern, sql, re.MULTILINE | re.DOTALL))
    if len(matches) != 1:
        raise ValueError(f"expected one {name} CTE, found {len(matches)}")
    return matches[0]


def identical_copies(sources, stage, names, reference):
    """Rebuild the named bodies from a single source and compare bytes, including newlines."""
    frozen = sources[stage]
    rebuilt = frozen
    differences = []
    for name in names:
        copy = block(rebuilt, name)
        canonical = block(sources[reference], name)["body"]
        if copy["body"] != canonical:
            differences.append(name)
        begin, end = copy.span("body")
        rebuilt = rebuilt[:begin] + canonical + rebuilt[end:]
    if rebuilt.encode("utf-8") != frozen.encode("utf-8"):
        raise ValueError(f"{stage} differs from {reference} in {', '.join(differences)}")


def check_cohort(sources):
    for stage in STAGES[1:]:
        identical_copies(sources, stage, COHORT, "Q06")
    identical_copies(sources, "Q07", ("in_icu", "cohort", "catalog", "prescription_rows", "order_selection", "pairs"), "Q06")
    identical_copies(sources, "Q09", ("in_icu", "prescription_rows"), "Q06")
    identical_copies(sources, "Q09", ("catalog",), "Q08")

    base_icu = block(sources["Q06"], "in_icu")["body"]
    followup_icu = block(sources["Q08"], "in_icu")["body"]
    if followup_icu == base_icu or followup_icu.replace("MAX(i.outtime) AS icu_exit_time, ", "", 1) != base_icu:
        raise ValueError("Q08 in_icu differs beyond ICU exit projection")
    base = block(sources["Q06"], "cohort")["body"]
    sensitivity = block(sources["Q09"], "cohort")["body"]
    if sensitivity == base or sensitivity.replace("p.hadm_id, p.specimen_id, p.organism_code", "p.hadm_id, p.organism_code", 1) != base:
        raise ValueError("Q09 cohort differs beyond specimen projection")
    # Q08 adds the follow-up horizon and panel stability to this index row.
    guard = "FROM earliest_events p\n  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1"
    for stage in STAGES:
        if guard not in block(sources[stage], "cohort")["body"].replace("\r\n", "\n"):
            raise ValueError(f"{stage} cohort index uniqueness guard")


def ast_map(sql):
    body = block(sql, "direct_tests")["body"].strip()
    _, marker, literals = body.partition("t.test) IN (")
    if not marker or not literals.endswith(")"):
        raise ValueError("direct_tests: unrecognised AST predicate")
    mapping = {}
    for literal in literals[:-1].split(","):
        match = re.fullmatch(r"'(\d{5}) ([^']+)'", literal.strip())
        if not match:
            raise ValueError(f"direct_tests: invalid AST literal {literal!r}")
        code, label = match.groups()
        insert(mapping, code, (label,))
    return mapping


def formulary_map(sql, stage):
    before, marker, rest = block(sql, "catalog")["body"].partition("FROM UNNEST([")
    structs, end, after = rest.partition("])")
    compact = stage in ("Q08", "Q09")
    if not marker or not end:
        raise ValueError(f"{stage}: unrecognised catalog")
    if compact:
        if ("product_code IN UNNEST(SPLIT(d.standard_codes,' ')) AS is_standard" not in before
                or "WHERE product_code<>''" not in after):
            raise ValueError(f"{stage}: standard order classification")
        split = "UNNEST(SPLIT(CONCAT(d.standard_codes,' ',d.special_codes),' ')) product_code"
    else:
        split = "UNNEST(SPLIT(reg.product_codes,' ')) formulary_code"
    if split not in after:
        raise ValueError(f"{stage}: catalog expansion")
    mapping = {}
    for line in structs.strip().splitlines():
        match = STRUCT.fullmatch(line.strip())
        if not match:
            raise ValueError(f"{stage}: unrecognised formulary row {line!r}")
        molecule, code, third, fourth = match.groups()
        direct_code = "" if code == "CAST(NULL AS INT64)" else code
        if compact:
            groups = (("standard", third), ("special", fourth))
        else:
            if third not in ("standard", "delegated_dosing", "protocol"):
                raise ValueError(f"{stage}: unknown order mode {third!r}")
            groups = (("standard" if third == "standard" else "special", fourth),)
        for kind, codes in groups:
            if not codes:
                continue
            for product in codes.split(" "):
                insert(mapping, product, (molecule, direct_code, kind))
    return mapping


def match_dictionary(stage, name, observed, expected):
    for key in sorted(observed.keys() | expected.keys()):
        if expected.get(key) != observed.get(key):
            raise ValueError(f"{stage} {name}: {key} expected {expected.get(key)}, found {observed.get(key)}")


class SharedRules(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = {}
        for stage in STAGES:
            path, = (ANALYSIS / "sql").glob(stage + "_*.sql")
            cls.sources[stage] = path.read_bytes().decode("utf-8")
        cls.ast = dictionary("ast_tests.csv", ("direct_ast_code", "normalised_laboratory_label"))
        cls.iv = dictionary("iv_formulary.csv", ("formulary_code", "molecule", "direct_ast_code", "order_class"))

    def test_shared_cohort_and_repeated_blocks(self):
        check_cohort(self.sources)

    def test_every_dictionary_entry_in_each_query(self):
        self.assertEqual(len(self.ast), 20)
        self.assertEqual(Counter(row[2] for row in self.iv.values()), {"standard": 75, "special": 9})
        self.assertEqual({row[1] for row in self.iv.values() if row[1]} - self.ast.keys(), set())
        for stage, sql in self.sources.items():
            with self.subTest(stage=stage):
                match_dictionary(stage, "AST", ast_map(sql), self.ast)
                match_dictionary(stage, "IV", formulary_map(sql, stage), self.iv)

    def test_cohort_mutations(self):
        for stage, name, old, new in (
            ("Q07", "earliest_events", "SELECT", "SELECT DISTINCT"),
            ("Q08", "in_icu", "z.index_time<i.outtime", "z.index_time<=i.outtime"),
            ("Q09", "cohort", "p.subject_id)=1", "p.subject_id)>1"),
        ):
            with self.subTest(stage=stage, cte=name):
                sql = self.sources[stage]
                original = block(sql, name)["body"]
                mutated = original.replace(old, new, 1)
                self.assertNotEqual(original, mutated)
                changed = {**self.sources, stage: sql.replace(original, mutated, 1)}
                with self.assertRaisesRegex(ValueError, name):
                    check_cohort(changed)

    def test_catalog_mutations(self):
        # Test both catalog layouts directly so the inter-query check cannot mask a bad mapping.
        cases = (
            ("Q06", "90028 CEFEPIME", "90028 CEFEPI", "AST", "90028"),
            ("Q07", "90028 CEFEPIME", "90022 CEFEPIME", "AST", "duplicate key"),
            ("Q07", "'standard', 'AMIK500'", "'delegated_dosing', 'AMIK500'", "IV", "AMIK500"),
            ("Q06", "'delegated_dosing' AS order_mode", "'other' AS order_mode", "IV", "unknown order mode"),
            ("Q08", "'AMIK500' AS standard_codes, 'AMIKDBRX' AS special_codes",
             "'AMIKDBRX' AS standard_codes, 'AMIK500' AS special_codes", "IV", "AMIK500"),
            ("Q09", "'AMIK500' AS standard_codes", "'AMIK500 AMIK500' AS standard_codes", "IV", "duplicate key"),
            ("Q06", "90014 AS ast_code", "CAST(NULL AS INT64) AS ast_code", "IV", "AMIKDBRX"),
            ("Q09", "'AMPICILLIN', 90004", "'AMIKACIN', 90004", "IV", "AMP1I"),
            ("Q07", "AZTR1000FB AZTR1000I", "AZTR1000I", "IV", "AZTR1000FB"),
            ("Q08", "'AMP1I', ''", "'AMP1I EXTRA', ''", "IV", "EXTRA"),
            ("Q08", "SPLIT(d.standard_codes,' ')) AS is_standard", "SPLIT(d.special_codes,' ')) AS is_standard",
             "IV", "standard order classification"),
        )
        for stage, old, new, name, error in cases:
            with self.subTest(stage=stage, edit=new):
                sql = self.sources[stage]
                self.assertIn(old, sql)
                changed = sql.replace(old, new, 1)
                with self.assertRaisesRegex(ValueError, error):
                    if name == "AST":
                        match_dictionary(stage, name, ast_map(changed), self.ast)
                    else:
                        match_dictionary(stage, name, formulary_map(changed, stage), self.iv)


if __name__ == "__main__":
    unittest.main(verbosity=2)
