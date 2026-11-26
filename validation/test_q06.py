"""Check the released Q06 classifier on fictional patient–drug pairs."""
from collections import Counter
from pathlib import Path
import sqlite3

SQL_DIR = Path(__file__).resolve().parents[1] / "analysis" / "sql"


class CountIf:
    def __init__(self):
        self.value = 0

    def step(self, value):
        self.value += bool(value)

    def finalize(self):
        return self.value


def database():
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.create_aggregate("COUNTIF", 1, CountIf)
    db.create_function("SAFE_DIVIDE", 2, lambda x, y: x / y if x is not None and y else None)
    db.create_function("IF", 3, lambda cond, yes, no: yes if cond else no)
    return db


def pair(sir=None, drug="ALPHA", certain=1, possible=0):
    return drug, sir, certain, possible


def optional(sir=None, drug="BETA"):
    return pair(sir, drug, certain=0, possible=1)


def fixture(db):
    # Expected category is assigned when writing each case, independently of SQL.
    cases = [
        ("S", 1, 1, [pair("S")]),
        ("R", 1, 2, [pair("R")]),
        ("I", 1, 3, [pair("I")]),
        ("untested", 1, 3, [pair()]),
        ("source present without antibiotic", 1, 4, []),
        ("missing source", 0, 5, []),
        ("only possible S", 1, 5, [optional("S")]),
        ("only possible R", 1, 5, [optional("R")]),
        ("only possible I", 1, 5, [optional("I")]),
        ("S with untested possible drug", 1, 1, [pair("S"), optional()]),
        ("R with possible R", 1, 2, [pair("R"), optional("R")]),
        ("R with possible S", 1, 5, [pair("R"), optional("S")]),
        ("R with possible I", 1, 5, [pair("R"), optional("I")]),
        ("R with possible untested drug", 1, 5, [pair("R"), optional()]),
        ("I with possible S", 1, 5, [pair("I"), optional("S")]),
        ("I with possible R", 1, 3, [pair("I"), optional("R")]),
        ("I with possible I", 1, 3, [pair("I"), optional("I")]),
        ("I with possible untested drug", 1, 3, [pair("I"), optional()]),
        ("I with unknown product", 1, 5, [pair("I"), optional(drug="UNRESOLVED_AMP")]),
        ("R with unknown product", 1, 5, [pair("R"), optional(drug="UNRESOLVED_AMP")]),
        ("I and R", 1, 3, [pair("I"), pair("R", "BETA")]),
        ("S and R", 1, 1, [pair("S"), pair("R", "BETA")]),
        ("overlapping orders for one agent with an S result", 1, 1, [pair("S", certain=2)]),
        ("S with unknown product", 1, 1, [pair("S"), optional(drug="UNRESOLVED_AMP")]),
        ("conflicting AST", 1, 3, [pair("CONFLICT")]),
        ("no direct test code in catalogue", 1, 3, [pair(drug="NO_DIRECT_CODE")]),
        ("same certain R drug has another possible order", 1, 2, [pair("R", possible=1)]),
    ]
    db.execute("""CREATE TABLE pairs(subject_id, organism_code, has_prescription_source, agent, ast_code,
                  n_standard_order_rows, n_definite_order_rows, possible, sir)""")
    expected = {}
    for i, (label, source, category, drugs) in enumerate(cases, 1):
        species = 80002 if i % 2 else 80004
        expected[i] = (species, category, label)
        for drug, sir, certain, possible in drugs or [(None, None, 0, 0)]:
            test_code = {"ALPHA": 90001, "BETA": 90002}.get(drug)
            db.execute("INSERT INTO pairs VALUES (?,?,?,?,?,?,?,?,?)",
                       (i, species, source, drug, test_code, certain, certain, possible, sir))
    return expected


def classifier(sql):
    return "WITH " + sql.split("-- Patient-level classification", 1)[1].replace("LOGICAL_OR(", "MAX(")


def verify():
    db = database()
    cases = fixture(db)
    sql = classifier((SQL_DIR / "Q06_IV_prescription_susceptibility_matching.sql").read_text(encoding="utf-8-sig"))
    patients = db.execute(sql.split(",\ngroup_summary AS (", 1)[0] + " SELECT * FROM classification").fetchall()
    assert len(patients) == len(cases)
    for r in patients:
        species, category, label = cases[r["subject_id"]]
        assert (r["organism_code"], r["category"]) == (species, category), label
        assert r["n_pairs_with_overlapping_orders"] == int(label.startswith("overlapping")), label
        if label.startswith("same certain"):
            assert r["n_possible_agents"] == 0
    start = "CROSS JOIN UNNEST(['TOTAL',"
    subgroup = sql.split(start, 1)[1].split("]) AS study_group", 1)[0]
    sql = sql.replace(start + subgroup + "]) AS study_group",
                      "CROSS JOIN json_each(json_array('TOTAL'," + subgroup + ")) AS g")
    sql = sql.replace("SELECT study_group, COUNT", "SELECT g.value AS study_group, COUNT")
    rows = db.execute(sql).fetchall()
    assert len(rows) == 3
    for row in rows:
        selected = [category for species, category, _ in cases.values()
                    if row["study_group"] in ("TOTAL", "E. coli" if species == 80002 else "K. pneumoniae")]
        counts = Counter(selected)
        for cat in range(1, 6):
            column = next(col for col in row.keys() if col.startswith(f"c{cat}_"))
            assert row[column] == counts[cat]
        assert row["index_patients"] == row["distinct_patients"] == len(selected)
        assert row["category_balance_difference"] == row["pair_balance_difference"] == 0
        denominator = len(selected) - counts[4]
        assert row["interpretability_denominator"] == denominator
        assert row["n_interpretable"] == counts[1] + counts[2]
        assert abs(row["interpretability_pct"] - 100 * (counts[1] + counts[2]) / denominator) < 0.050001
    total = next(row for row in rows if row["study_group"] == "TOTAL")
    assert total["conflicting_pairs"] == total["pairs_without_ast_code"] == 1
    assert total["pairs_with_overlapping_orders"] == total["pairs_with_ast_code_but_no_test_at_index"] == 1
    db.execute("DELETE FROM pairs WHERE subject_id<>5")
    rows = db.execute(sql).fetchall()
    assert len(rows) == 2
    assert all(r["interpretability_denominator"] == 0 and r["interpretability_pct"] is None for r in rows)
    print("Q06 PASS: 27 fictional patients, five categories, three reporting groups and zero-denominator check.")


if __name__ == "__main__":
    verify()
