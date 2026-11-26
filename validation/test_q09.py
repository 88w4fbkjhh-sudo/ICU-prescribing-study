"""Check Q09's six sensitivity analyses using invented prescription pairs and specimens."""
import re

from test_q06 import SQL_DIR, database, fixture


def specimens(db, cases):
    db.executescript("""
        CREATE TABLE cohort(subject_id, specimen_id, organism_code);
        CREATE TABLE micro(specimen_id, organism_code, isolate_number, organism_name, sir);
    """)
    names = {80002:"ESCHERICHIA COLI", 80004:"KLEBSIELLA PNEUMONIAE", 81000:"ORGANISM B", 81001:"ORGANISM C"}
    for patient, (code, _, _) in cases.items():
        db.execute("INSERT INTO cohort VALUES (?,?,?)", (patient, patient, code))
        db.execute("INSERT INTO micro VALUES (?,?,1,?,'S')", (patient, code, names[code]))
    # Additional rows have no AST. Specimens 8080 and 8081 are subsequent draws, outside the index cohort.
    observations = [
        (1,81000,1,None), (8080,80002,1,None), (2,80004,2,None), (3,80002,1,None),
        (4,None,None,"NO GROWTH"), (5,None,None,None), (6,None,None,"UNMAPPED ORGANISM"),
        (7,81001,None,None), (8,81000,1,None), (8,81000,1,None), (8081,81000,1,None),
        (9,None,None,"CANCELLED"), (10,None,None,"NO ORGANISMS SEEN"), (11,80002,None,None),
        (12,None,None,"KLEBSIELLA PNEUMONIAE"), (8030,None,None,"NO GROWTH"),
        (14,None,None,"NO GROWTH. NO ORGANISMS"), (15,80004,2,None), (16,90856,None,"CONTROL"),
    ]
    for specimen, code, isolate, name in observations:
        db.execute("INSERT INTO micro VALUES (?,?,?,?,NULL)", (specimen, code, isolate, name or names.get(code)))


def local_dialect(sql):
    part = "WITH " + sql[sql.index("organisms AS ("):sql.index("specimens AS (")] + sql[sql.index("per_patient AS ("):]
    part = part.replace("ARRAY_AGG(DISTINCT IF(organism_code IS NULL,organism_name,NULL) IGNORE NULLS)",
                        "JSON_GROUP_ARRAY(DISTINCT organism_name) FILTER (WHERE organism_code IS NULL AND organism_name IS NOT NULL)")
    part = part.replace("LOGICAL_OR(", "MAX(")
    part = part.replace("FROM UNNEST(d.organism_names_without_code) organism_name", "FROM JSON_EACH(d.organism_names_without_code) x")
    part = part.replace("WHERE organism_name<>CASE", "WHERE x.value<>CASE")
    prefix, fields = part.split("FROM counts_by_analysis a CROSS JOIN UNNEST([", 1)
    prefix = prefix.replace("SELECT r.analysis, r.with_s, r.denominator,",
                            "SELECT r.analysis AS analysis, r.with_s AS with_s, r.denominator AS denominator,")
    structs = re.findall(r"STRUCT\((\d+)(?: AS sort_order)?,\s*'([^']+)'(?: AS analysis)?,"
                         r"\s*(a\.\w+)(?: AS with_s)?,\s*(a\.\w+)(?: AS denominator)?\)", fields)
    assert len(structs) == 6
    entries = [f"JSON_OBJECT('sort_order',{order},'analysis','{name}','with_s',{n},'denominator',{d})"
               for order, name, n, d in structs]
    result = prefix + "FROM counts_by_analysis a CROSS JOIN JSON_EACH(JSON_ARRAY(" + ",".join(entries) + ")) r ORDER BY r.sort_order"
    result = re.sub(r"\br\.(analysis|with_s|denominator|sort_order)\b", r"(r.value->>'$.\1')", result)
    # sqlite3 returns NULL for a user-defined aggregate on empty input. BigQuery COUNTIF returns zero.
    return re.sub(r"COUNTIF\(([^\n]*?)\) AS (\w+)", r"COALESCE(COUNTIF(\1),0) AS \2", result)


def verify():
    db = database()
    db.create_function("REGEXP_CONTAINS", 2, lambda value, pattern: bool(re.search(pattern, value)))
    cases = fixture(db)
    specimens(db, cases)
    sql = (SQL_DIR / "Q09_sensitivity_analyses.sql").read_text(encoding="utf-8-sig")
    earlier = (SQL_DIR / "Q07_uncertainty_audit.sql").read_text(encoding="utf-8-sig")
    # Up to grouping by specimen composition, both analyses select the same original index.
    for begin, end in [("specimens AS (", "cohort AS ("), ("cohort AS (", "catalog AS (")]:
        fragment = sql[sql.index(begin):sql.index(end)].replace("p.hadm_id, p.specimen_id, p.organism_code", "p.hadm_id, p.organism_code")
        assert fragment == earlier[earlier.index(begin):earlier.index(end)]
    query = local_dialect(sql)
    rows = db.execute(query.split(",\ncounts_by_analysis AS (", 1)[0] + " SELECT * FROM assessment").fetchall()
    assert {r["subject_id"] for r in rows} == cases.keys()
    multi, uncertain = {1, 7, 8, 15}, {6}
    ids = set(cases)
    mono = ids - multi - uncertain
    for r in rows:
        patient = r["subject_id"]
        assert r["category"] == cases[patient][1]
        assert r["specimen_type"] == ("mono" if patient in mono else "multiple_organism_codes" if patient in multi else "uncertain_composition")
    pairs = db.execute("SELECT * FROM pairs").fetchall()
    certain = {r["subject_id"] for r in pairs if r["n_definite_order_rows"]}
    possible = [r for r in pairs if r["possible"] and not r["n_definite_order_rows"]]
    clear = {r["subject_id"] for r in pairs if r["has_prescription_source"]} - {r["subject_id"] for r in possible}
    iv_clear = clear & certain
    c1 = {patient for patient, (_, cat, _) in cases.items() if cat == 1}
    possible_s = {r["subject_id"] for r in possible if r["sir"] == "S"}
    extreme = {patient for patient, (_, cat, _) in cases.items() if cat in (1,3,5)}
    expected = [
        (len(c1), len(ids)), (len(c1 & mono), len(mono)), (len(c1 & clear), len(clear)),
        (len(c1 & iv_clear), len(iv_clear)), (len(c1 | possible_s), len(ids)), (len(extreme), len(ids)),
    ]
    result = db.execute(query).fetchall()
    assert [(r["with_s"], r["denominator"]) for r in result] == expected
    for row, (n, d) in zip(result, expected, strict=True):
        assert row["percent"] == round(100 * n / d, 1)
        assert abs(row["difference_vs_primary_pp"] - 100 * (n / d - len(c1) / len(ids))) < 0.050001
    assert result[1]["excluded_specimens_with_multiple_organism_codes"] == 4
    assert result[1]["excluded_specimens_with_uncertain_composition"] == 1
    # No mono patients, then no patients in any group.
    db.execute("DELETE FROM cohort WHERE subject_id<>1")
    empty_mono = db.execute(query).fetchall()[1]
    assert empty_mono["denominator"] == 0 and empty_mono["percent"] is None and empty_mono["difference_vs_primary_pp"] is None
    db.execute("DELETE FROM cohort")
    empty = db.execute(query).fetchall()
    assert len(empty) == 6
    assert all(r["with_s"] == r["denominator"] == 0 and r["percent"] is None and r["difference_vs_primary_pp"] is None for r in empty)
    print("Q09 PASS: 27 patients, 22 mono/4 multiple/1 uncertain, all six sensitivity analyses and zero denominators.")


if __name__ == "__main__":
    verify()
