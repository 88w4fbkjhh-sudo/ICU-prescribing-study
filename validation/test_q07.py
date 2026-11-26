"""Check Q07's reasons and overlapping flags on fictional patient–drug pairs."""
from collections import Counter, defaultdict

from test_q06 import SQL_DIR, classifier, database, fixture


def verify():
    db = database()
    cases = fixture(db)
    # One patient has several concurrent reasons and two R pairs.
    db.executemany("INSERT INTO pairs VALUES (40,80002,1,?,?,1,1,0,?)", [
        ("alpha", 1, "I"), ("beta", 2, "CONFLICT"), ("gamma", 3, None),
        ("delta", 4, "R"), ("epsilon", 5, "R"),
    ])
    query = classifier((SQL_DIR / "Q07_uncertainty_audit.sql").read_text(encoding="utf-8-sig"))
    query = query.replace("FROM UNNEST([1,2,3,4,5]) AS cat", """
        FROM (SELECT 1 AS cat UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5)
    """)
    rows = db.execute(query).fetchall()
    counts = Counter({3: 1})
    counts.update(cat for _, cat, _ in cases.values())
    observed = Counter()
    for r in rows:
        assert r["primary_reason"] != "requires_review"
        observed[r["category"]] += r["patients"]
    assert observed == counts

    pairs = defaultdict(list)
    for p in db.execute("SELECT * FROM pairs"):
        pairs[p["subject_id"]].append(p)
    flags, reasons = Counter(), Counter()
    for patient, dataset in pairs.items():
        definite = [p for p in dataset if p["n_definite_order_rows"] > 0]
        possible = [p for p in dataset if p["n_definite_order_rows"] == 0 and p["possible"]]
        r_count = sum(p["sir"] == "R" for p in definite)
        category = 3 if patient == 40 else cases[patient][1]
        if category in (1, 2, 4):
            reason = {1: "at_least_one_s", 2: "all_r", 4: "no_active_iv_order_identified"}[category]
        elif category == 3:
            if any(p["sir"] == "CONFLICT" for p in definite):
                reason = "conflicting_direct_test"
            elif any(p["sir"] == "I" for p in definite):
                reason = "i_result"
            elif any(p["ast_code"] is None for p in definite):
                reason = "agent_without_mapped_ast_code"
            else:
                reason = "mapped_ast_code_but_no_test_at_index"
        elif not dataset[0]["has_prescription_source"]:
            reason = "no_prescription_source"
        elif not definite:
            reason = "possible_agents_only"
        elif r_count == len(definite):
            reason = "all_definite_agents_r_with_another_possible_agent_without_definite_r"
        else:
            reason = "partly_interpretable_definite_regimen_with_possible_s_or_unresolved_amp"
        reasons[(category, reason)] += 1
        flags.update({
            "patients_with_definite_r": bool(r_count), "definite_r_pairs": r_count,
            "with_definite_i": any(p["sir"] == "I" for p in definite),
            "with_conflicting_test": any(p["sir"] == "CONFLICT" for p in definite),
            "with_definite_agent_without_ast_code": any(p["ast_code"] is None for p in definite),
            "with_ast_code_but_no_test_at_index": any(p["ast_code"] is not None and p["sir"] is None for p in definite),
            "with_possible_agent_with_s": any(p["sir"] == "S" for p in possible),
            "with_unresolved_amp": any(p["agent"] == "UNRESOLVED_AMP" for p in possible),
            "with_possible_agent_without_definite_r": any(p["sir"] != "R" for p in possible),
        })
    assert {(r["category"], r["primary_reason"]): r["patients"] for r in rows} == reasons
    for name, expected in flags.items():
        assert sum(r[name] for r in rows) == expected, name
    conflict = next(r for r in rows if r["primary_reason"] == "conflicting_direct_test")
    assert tuple(conflict[k] for k in ("patients", "with_definite_i", "with_conflicting_test",
                                       "with_ast_code_but_no_test_at_index", "patients_with_definite_r", "definite_r_pairs")) == (2, 1, 2, 1, 1, 2)
    db.execute("DELETE FROM pairs")
    empty = db.execute(query).fetchall()
    assert [r["category"] for r in empty] == list(range(1, 6))
    assert all(r["primary_reason"] == "no_patients" and not any(tuple(r)[2:]) for r in empty)
    print("Q07 PASS: 28 fictional patients, category reasons, overlapping flags, R pairs versus patients and empty cohort.")


if __name__ == "__main__":
    verify()
