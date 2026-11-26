"""Print three fictional, time-indexed prescription and susceptibility cards."""

import sqlite3

ISO_02_FOLLOWUP = "2030-01-15 14:00"


def build_demo():
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.executescript("""
        CREATE TABLE isolates (id TEXT PRIMARY KEY, organism TEXT, reference_time TEXT);
        CREATE TABLE rx (id TEXT PRIMARY KEY, isolate_id TEXT, drug TEXT, route TEXT,
                         start_time TEXT, stop_time TEXT);
        CREATE TABLE ast (id TEXT PRIMARY KEY, isolate_id TEXT, drug TEXT,
                          method TEXT, category TEXT, updated_at TEXT);
    """)
    # All timestamps below use the same fictional date and time zone.
    def at(clock):
        return "2030-01-15 " + clock if clock else None

    db.executemany("INSERT INTO isolates VALUES (?, ?, ?)", [
        ("ISO-01", "Escherichia coli", at("10:00")),
        ("ISO-02", "Klebsiella pneumoniae", at("11:00")),
        ("ISO-03", "Escherichia coli", at("12:00")),
    ])
    orders = [
        ("RX-01", "ISO-01", "Compound A", "IV", "08:00", "16:00"),
        ("RX-02", "ISO-01", "Compound B", "IV", "10:00", "15:00"),
        ("RX-03", "ISO-02", "Compound B", "IV", "09:30", "15:00"),
        ("RX-04", "ISO-02", "Compound A", "oral", "09:00", "13:00"),
        ("RX-08", "ISO-02", "Compound A", "IV", "14:00", "19:00"),
        ("RX-05", "ISO-03", "Compound A", "IV", "09:00", "17:00"),
        ("RX-06", "ISO-03", "Compound B", "IV", "10:00", "18:00"),
        ("RX-07", "ISO-03", "Compound C", "IV", "10:30", None),
    ]
    db.executemany("INSERT INTO rx VALUES (?, ?, ?, ?, ?, ?)",
                   [(i, case, drug, route, at(start), at(stop))
                    for i, case, drug, route, start, stop in orders])
    results = [
        ("AST-01", "ISO-01", "Compound A", "direct", "R", "10:00"),
        ("AST-02", "ISO-01", "Compound B", "direct", "S", "10:00"),
        ("AST-03", "ISO-02", "Compound B", "direct", "R", "11:00"),
        ("AST-05", "ISO-02", "Compound A", "direct", "S", "11:00"),
        ("AST-06", "ISO-03", "Compound A", "direct", "I", "12:00"),
        ("AST-07", "ISO-03", "Compound C", "direct", "S", "12:00"),
        ("AST-08", "ISO-03", "Compound B", "inferred", "S", "12:00"),
    ]
    db.executemany("INSERT INTO ast VALUES (?, ?, ?, ?, ?, ?)",
                   [(i, case, drug, method, category, at(t))
                    for i, case, drug, method, category, t in results])
    return db


def exposure(order, reference):
    if order["route"] != "IV":
        return "outside IV scope"
    start, stop = order["start_time"], order["stop_time"]
    if start and start > reference:
        return "outside time window"
    if start and stop and start >= stop:
        return "possible IV"
    if stop and stop <= reference:
        return "outside time window"
    return "confirmed IV" if start and stop else "possible IV"


def classify(confirmed, possible):
    # Each drug occurs once here, even when multiple order rows describe it.
    if "S" in confirmed:
        return "C1", "At least one confirmed IV prescription has a direct S result."
    if not confirmed:
        if possible:
            return "C5", "IV prescription timing is uncertain."
        return "C4", "The available order source identifies no IV order at this time."
    if set(confirmed) == {"R"}:
        if any(category != "R" for category in possible):
            return "C5", "An uncertain order could change the all-R classification."
        return "C2", "All confirmed IV prescriptions have direct R results."
    if "S" in possible:
        return "C5", "An uncertain order has a direct S result that could change the classification."
    return "C3", "Confirmed IV exposure includes an I, a conflict or a missing direct result."


def card(db, isolate_id, review_time=None):
    isolate = dict(db.execute("SELECT * FROM isolates WHERE id = ?", (isolate_id,)).fetchone())
    reference = review_time or isolate["reference_time"]
    isolate["review_time"] = reference
    orders = db.execute("SELECT * FROM rx WHERE isolate_id = ? ORDER BY id", (isolate_id,))
    evidence = []
    confirmed, possible = {}, {}
    for order in orders:
        matches = [dict(r) for r in db.execute("""
            SELECT id, category, updated_at FROM ast
            WHERE isolate_id = ? AND drug = ? AND method = 'direct' AND updated_at <= ?
            ORDER BY updated_at, id
        """, (isolate_id, order["drug"], reference))]
        categories = {r["category"] for r in matches}
        result = next(iter(categories)) if len(categories) == 1 else (
            "conflict" if categories else "no direct result")
        status = exposure(order, reference)
        if status == "confirmed IV":
            confirmed[order["drug"]] = result
        elif status == "possible IV":
            possible[order["drug"]] = result
        evidence.append((dict(order), status, result, matches))
    possible = {drug: result for drug, result in possible.items() if drug not in confirmed}
    category, description = classify(confirmed.values(), possible.values())
    return isolate, category, description, evidence


def print_card(record):
    isolate, category, description, evidence = record
    print(f"\n{isolate['id']} | {isolate['organism']} | review time {isolate['review_time']}")
    print(f"{category} | {description}")
    for order, status, result, matches in evidence:
        if order["start_time"] and order["start_time"] > isolate["review_time"]:
            continue
        start, stop = order["start_time"] or "unknown", order["stop_time"] or "unknown"
        print(f"  {order['id']} | {order['drug']} | {order['route']} | {start} to {stop} | {status}")
        provenance = ", ".join(f"{r['id']} {r['category']} at {r['updated_at']}" for r in matches)
        detail = f" ({provenance})" if provenance else " at the reference time"
        print(f"    Isolate-matched direct AST: {result}{detail}")


def verify(db):
    first = card(db, "ISO-01")
    assert first[1] == "C1" and [e[2] for e in first[3]] == ["R", "S"]
    # The S-bearing order begins exactly at the reference time and is included.
    assert first[3][1][1] == "confirmed IV"
    second = card(db, "ISO-02")
    assert second[1] == "C2"
    assert [r["id"] for r in second[3][0][3]] == ["AST-03"]
    assert second[3][1][1:3] == ("outside IV scope", "S")
    assert second[3][2][1:3] == ("outside time window", "S")
    followup = card(db, "ISO-02", ISO_02_FOLLOWUP)
    assert followup[1] == "C1" and followup[3][2][1:3] == ("confirmed IV", "S")
    assert followup[3][0][1:3] == ("confirmed IV", "R")
    assert [r["id"] for r in followup[3][2][3]] == ["AST-05"]
    assert db.execute("SELECT COUNT(*) FROM ast WHERE isolate_id='ISO-02' AND updated_at<>?",
                      (second[0]["reference_time"],)).fetchone()[0] == 0
    third = card(db, "ISO-03")
    assert third[1] == "C5"
    assert [e[2] for e in third[3]] == ["I", "no direct result", "S"]
    assert third[3][2][1] == "possible IV"
    # With a documented stop exactly at the reference time, RX-07 no longer counts.
    db.execute("SAVEPOINT boundary_test")
    try:
        db.execute("UPDATE rx SET stop_time=? WHERE id='RX-07'", (third[0]["reference_time"],))
        changed = card(db, "ISO-03")
        assert changed[1] == "C3" and changed[3][2][1] == "outside time window"
    finally:
        db.execute("ROLLBACK TO boundary_test")
        db.execute("RELEASE boundary_test")


if __name__ == "__main__":
    with build_demo() as connection:
        verify(connection)
        print("Synthetic prescription review | direct AST as of the reference time")
        print("All case, compound, order and test identifiers are fictional.")
        for item in connection.execute("SELECT id FROM isolates ORDER BY id"):
            print_card(card(connection, item["id"]))
            if item["id"] == "ISO-02":
                print_card(card(connection, "ISO-02", ISO_02_FOLLOWUP))
