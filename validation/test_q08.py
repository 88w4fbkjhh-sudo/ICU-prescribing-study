"""Exercise the Q08 24-hour follow-up on fictional patients with SQLite.

The fixture provides one identified index isolate per patient. It executes the
stored lab-panel summary, then the actual SQL from the prescription/admission
join through the three final aggregate rows. BigQuery arrays, timestamps and
the median window are mapped to equivalent SQLite operations.
"""
from pathlib import Path
import sqlite3
import statistics


SQL_PATH = Path(__file__).resolve().parents[1] / "analysis" / "sql" / "Q08_follow_up_24h.sql"
US_PER_HOUR = 3_600_000_000
C, X, Z = "cefepime", "ceftriaxone", "cefazolin"
DRUGS = {
    C: (90028, "CEFE1I"),
    X: (90018, "CEFR1I"),
    Z: (90005, "CEFA1I"),
    "vancomycin": (None, "VANC1I"),
}
EVENT = "event"
NO = "no_event_by_24h"
UNCERTAIN = "uncertain"
ICU_EXIT = "icu_exit"
DEATH = "death"
UNEVALUABLE = "unevaluable"
EXCLUDED = "outside_followup_analysis"


def ticks(hours):
    return None if hours is None else round(hours * US_PER_HOUR)


def fixture(db):
    db.executescript("""
      CREATE TABLE cohort(subject_id, hadm_id, organism_code, index_time, followup_horizon, icu_exit_time);
      CREATE TABLE admissions(subject_id, hadm_id, deathtime, hospital_expire_flag);
      CREATE TABLE lab(subject_id, test_code, test_update_time, sir);
      CREATE TABLE catalog(agent, ast_code, product_code, is_standard);
      CREATE TABLE prescriptions(subject_id, hadm_id, starttime, stoptime,
                                 formulary_drug_cd, route, drug_type, drug);
    """)
    db.executemany("INSERT INTO catalog VALUES (?,?,?,1)",
                   [(drug.upper(), code, form) for drug, (code, form) in DRUGS.items()])
    expected = {}

    def add(label, outcome, lab=(), orders=(), *, exit_hour=55, death=None,
            expire_without_time=False, has_admission=True, has_source=True, species=80002):
        subject = len(expected) + 1
        admission = 100 + subject
        expected[subject] = (label, outcome)
        db.execute("INSERT INTO cohort VALUES (?,?,?,0,?,?)",
                   (subject, admission, species, ticks(24), ticks(exit_hour)))
        if has_admission:
            db.execute("INSERT INTO admissions VALUES (?,?,?,?)",
                       (subject, admission, ticks(death), expire_without_time or death is not None))
        for drug, sir, t_lab in [(Z, "R", 0), *lab]:
            db.execute("INSERT INTO lab VALUES (?,?,?,?)", (subject, DRUGS[drug][0], ticks(t_lab), sir))
        if has_source:
            db.execute("INSERT INTO prescriptions VALUES (?,?,0,1,'OTHER','PO','MAIN','other')",
                       (subject, admission))
        for drug, start, stop, *extra in orders:
            options = extra[0] if extra else {}
            form = DRUGS.get(drug, (None, drug))[1]
            db.execute("INSERT INTO prescriptions VALUES (?,?,?,?,?,?,?,?)", (
                subject, admission + options.get("other_admission", 0), ticks(start), ticks(stop), form,
                options.get("route", "IV"), options.get("type", "MAIN"), drug,
            ))

    s = [(C, "S", 0)]
    r = [(C, "R", 0)]
    us = 1 / US_PER_HOUR
    add("order after S", EVENT, s, [(C,2,6)])
    add("ongoing order precedes first S", UNEVALUABLE, [(C,"S",5)], [(C,-7,7)])
    add("simultaneous new order and S", UNEVALUABLE, [(C,"S",3)], [(C,3,8)])
    add("order ends when late S appears", UNEVALUABLE, [(C,"S",4)], [(C,-1,4)])
    add("order starts at ICU exit", ICU_EXIT, s, [(C,4,9)], exit_hour=4)
    add("order starts at death", DEATH, s, [(C,3,9)], death=3)
    add("order at 24 hours", EVENT, s, [(C,24,30)])
    add("order at 24 hours and ICU exit", ICU_EXIT, s, [(C,24,30)], exit_hour=24)
    add("order after horizon", NO, s, [(C,25,30)])
    add("missing end", UNCERTAIN, s, [(C,2,None)])
    add("possible PB route", UNCERTAIN, s, [(C,2,6,{"route":"PB"})])
    add("source missing", UNCERTAIN, s, has_source=False)
    add("R plus unmapped antimicrobial", NO, r, [(C,-3,16),("vancomycin",-2,6)])
    add("missing start, stop before index", NO, s, [(C,None,-1)])
    add("duplicate orders and duplicate S", EVENT, s+s, [(C,2,6),(C,2,7),(C,3,7)])
    add("index S active", EXCLUDED, s, [(C,-2,4)])
    add("order in other admission", NO, s, [(C,2,6,{"other_admission":1000})])
    add("S updated after ICU exit", UNEVALUABLE, [(C,"S",15)], [(C,1,40)], exit_hour=7)
    add("S updated after horizon and order end", UNEVALUABLE, [(C,"S",26)], [(C,-1,25)])
    add("conflicting S and R in later update", UNEVALUABLE, [(C,"S",5),(C,"R",5)], [(C,-1,12)])
    add("possible exposure before certain event", EVENT, s, [(C,None,4),(C,10,23)])
    add("two drugs with discordant panel", EVENT, s+[(X,"R",0)], [(C,4,6),(X,-2,9)], species=80004)
    add("possible exposure starts beyond follow-up", NO, s, [(C,28,None)])
    add("unknown start and stop at later S", UNEVALUABLE, [(C,"S",5)], [(C,None,5)])
    add("S before ICU exit and death", EVENT, s, [(C,2,15)], exit_hour=3, death=5)
    add("only the untested agent is prescribed", NO, r, [("vancomycin",-2,27)])
    add("unresolved AMP identity", UNCERTAIN, s, [("AMP",3,6,{"type":"BASE"})])
    add("S first documented at horizon", UNEVALUABLE, [(C,"S",24)], [(C,3,30)])
    add("order already active at later S with renewal", UNEVALUABLE, [(C,"S",5)], [(C,3,30),(C,5,31)])
    add("later death does not extend ICU follow-up", ICU_EXIT, s, [(C,16,34)], exit_hour=5, death=15)
    add("inverted interval", UNCERTAIN, s, [(C,2,-4)])
    add("death before index", UNEVALUABLE, s, [(C,2,9)], death=-2)
    add("uncertain order for an agent with a known R result", NO, r, [(C,2,None)])
    add("order and death at horizon", DEATH, s, [(C,24,28)], death=24)
    add("S order starts at index", EXCLUDED, s, [(C,0,20)])
    add("earliest of two S orders", EVENT, s+[(X,"S",0)], [(X,21,36),(C,3,7)])
    add("S order ends exactly at index", NO, s, [(C,-2,0)])
    add("missing start, stop at first tick", NO, s, [(C,None,us)])
    add("first representable instant", EVENT, s, [(C,us,2*us)])
    add("ICU interval ends before first included tick", ICU_EXIT, s, [(C,us,2*us)], exit_hour=us)
    add("S and R conflict at index", UNEVALUABLE, s+r, [(C,-2,3)])
    add("missing start, known stop", UNCERTAIN, s, [(C,None,4)])
    add("missing start, stop at index", NO, s, [(C,None,0)])
    add("missing start, stop after exit", ICU_EXIT, s, [(C,None,9)], exit_hour=3)
    add("missing start, stop at exit", ICU_EXIT, s, [(C,None,3)], exit_hour=3)
    add("missing start, no tick before exit", ICU_EXIT, s, [(C,None,4)], exit_hour=us)
    add("missing start, known R", NO, r, [(C,None,4)])
    add("missing start and certain S already at index", EXCLUDED, s, [(C,None,4),(C,-2,2)])
    add("hospital death flagged without known time", UNEVALUABLE, expire_without_time=True)
    add("admission record missing", UNEVALUABLE, has_admission=False)
    return expected


class CountIf:
    def __init__(self):
        self.count = 0

    def step(self, value):
        self.count += int(bool(value))

    def finalize(self):
        return self.count


class Median:
    def __init__(self):
        self.values = []

    def step(self, value):
        if value is not None:
            self.values.append(value)

    def finalize(self):
        return statistics.median(self.values) if self.values else None


def sqlite_query(db, sql):
    expression = sql.split("SELECT AS STRUCT test_code,",1)[1].split("FROM UNNEST(p.results)",1)[0]
    db.execute("CREATE TEMP TABLE panel AS SELECT subject_id, test_code," +
               expression.replace("p.index_time","0") + "FROM lab GROUP BY subject_id, test_code")
    body = sql[sql.index("orders AS ("):]
    substitutions = [
        ("`physionet-data.mimiciv_3_1_hosp.admissions`", "admissions"),
        ("`physionet-data.mimiciv_3_1_hosp.prescriptions`", "prescriptions"),
        ("UNNEST(o.panel) x WHERE", "panel x WHERE x.subject_id=o.subject_id AND"),
        ("DATETIME_ADD(index_time,INTERVAL 1 MICROSECOND)", "(index_time+1)"),
        ("DATETIME_DIFF(t_S,index_time,MICROSECOND)", "(t_S-index_time)"),
        ("LOGICAL_OR(", "MAX("),
        ("SELECT r.*, study_group,", "SELECT r.*, IF(g=1,'TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae')) AS study_group,"),
        ("CROSS JOIN UNNEST(['TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae')]) study_group",
         "CROSS JOIN (SELECT 1 AS g UNION ALL SELECT 2)"),
        ("PERCENTILE_CONT(hours,0.5) OVER(PARTITION BY study_group)",
         "(SELECT MEDIAN(gg.hours) FROM study_groups gg WHERE gg.study_group=g.study_group)"),
    ]
    for source, dest in substitutions:
        assert source in body, ("SQLite adapter out of sync", source)
        body = body.replace(source, dest)
    return "WITH " + body


def verify():
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.create_function("IF", 3, lambda condition, yes, no: yes if condition else no)
    db.create_function("GREATEST", -1, lambda *values: None if None in values else max(values))
    db.create_function("LEAST", -1, lambda *values: None if None in values else min(values))
    db.create_aggregate("COUNTIF", 1, CountIf)
    db.create_aggregate("MEDIAN", 1, Median)
    cases = fixture(db)
    panels = {
        "single S": ([(0,"S")], ("S",1)),
        "duplicate S": ([(0,"S"),(0,"S")], ("S",1)),
        "same-time conflict": ([(0,"S"),(0,"R")], (None,0)),
        "new test": ([(2,"S")], (None,0)),
        "repeated later": ([(0,"S"),(3,"S")], ("S",0)),
        "missing timestamp": ([(None,"S")], (None,0)),
        "changed later": ([(0,"R"),(4,"S")], ("R",0)),
    }
    for label, (records, _) in panels.items():
        db.executemany("INSERT INTO lab VALUES (?,1,?,?)",
                       [(label, ticks(hour), sir) for hour, sir in records])
    query = sqlite_query(db, SQL_PATH.read_text(encoding="utf-8-sig"))
    for label, (_, expect) in panels.items():
        row = db.execute("SELECT sir,stable FROM panel WHERE subject_id=?", (label,)).fetchone()
        assert tuple(row) == expect, (label, tuple(row), expect)
    patient_query = query.split("study_groups AS (",1)[0].rstrip().rstrip(",") + " SELECT * FROM results"
    rows = db.execute(patient_query).fetchall()
    by_label = {}
    for row in rows:
        label, expect = cases[row["subject_id"]]
        assert label not in by_label
        assert row["outcome"] == expect, (label,dict(row),expect)
        by_label[label] = row
    assert len(by_label) == len(cases) == 50

    for label, hour in {
        "order after S": 2, "order at 24 hours": 24, "duplicate orders and duplicate S": 2,
        "possible exposure before certain event": 10, "two drugs with discordant panel": 4,
        "S before ICU exit and death": 2, "earliest of two S orders": 3,
        "first representable instant": 1/US_PER_HOUR,
    }.items():
        assert by_label[label]["t_S"] == ticks(hour), (label, dict(by_label[label]))
    possible_earlier = {label for label, row in by_label.items() if row["possible_pair_time"] is not None
                        and row["t_S"] is not None and row["possible_pair_time"] < row["t_S"]}
    assert possible_earlier == {"possible exposure before certain event"}
    for label, instant in {
        "missing start, stop before index": None, "missing start, stop at index": None,
        "missing start, stop at first tick": None, "missing start, known stop": 1,
        "missing start, stop after exit": 1, "missing start, stop at exit": 1,
        "missing start, no tick before exit": None, "missing start, known R": None,
        "possible exposure before certain event": 1, "missing start and certain S already at index": 1,
    }.items():
        assert by_label[label]["possible_pair_time"] == instant, (label, dict(by_label[label]))

    groups = db.execute(query).fetchall()
    assert [g["study_group"] for g in groups] == ["TOTAL", "E. coli", "K. pneumoniae"]
    for g in groups:
        selected = [r for r in rows if g["study_group"] == "TOTAL"
                    or {80002:"E. coli", 80004:"K. pneumoniae"}[r["organism_code"]] == g["study_group"]]
        events = [r for r in selected if r["outcome"] == EVENT]
        hours = [r["t_S"]/US_PER_HOUR for r in events]
        assert g["followup_balance_difference"] == 0
        assert g["index_patients"] == len(selected)
        assert g["eligible_patients"] == sum(r["category"] != 1 for r in selected)
        assert g["first_definite_pair_with_new_order"] == len(events)
        assert g["hours_median"] == (round(statistics.median(hours),2) if hours else None)
        assert g["interrupted_followup_with_uncertain_exposure"] == sum(
            r["outcome"] in {ICU_EXIT, DEATH} and (not r["has_prescription_source"] or r["possible_pair_time"] is not None)
            for r in selected
        )
    db.close()
    print(f"Q08 PASS: {len(cases)} synthetic patients, {len(panels)} panel cases, {len(groups)} aggregate rows.")


if __name__ == "__main__":
    verify()
