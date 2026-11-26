"""Use invented ICU stays, laboratory rows, prescription orders and a four-drug formulary."""
from test_q06 import SQL_DIR, database


def local_dialect(sql):
    # Represent laboratory arrays as JSON and QUALIFY as a windowed subquery.
    part = sql[sql.index("direct_tests AS ("):sql.index("catalog AS (")]
    part = part.replace("ARRAY_AGG(STRUCT(test_code, sir, test_update_time))",
                        "JSON_GROUP_ARRAY(JSON_OBJECT('test_code',test_code,'sir',sir,'test_update_time',test_update_time))")
    part = part.replace("ANY_VALUE(z.results)", "MIN(z.results)")
    part = part.replace("  SELECT a.* FROM in_icu a\n  QUALIFY DENSE_RANK() OVER (PARTITION BY subject_id ORDER BY index_time)=1",
                        """  SELECT * FROM (SELECT a.*, DENSE_RANK() OVER
                           (PARTITION BY subject_id ORDER BY index_time) AS rnk FROM in_icu a) WHERE rnk=1""")
    part = part.replace("ARRAY(\n      SELECT AS STRUCT r.test_code,",
                        """(SELECT JSON_GROUP_ARRAY(JSON_OBJECT('test_code',test_code,'sir',sir))
                         FROM (SELECT r.value->>'$.test_code' AS test_code,""")
    part = part.replace("FROM UNNEST(p.results) r", "FROM JSON_EACH(p.results) r")
    part = part.replace("r.sir", "(r.value->>'$.sir')").replace("r.test_update_time", "(r.value->>'$.test_update_time')")
    part = part.replace("GROUP BY r.test_code", "GROUP BY r.value->>'$.test_code')")
    part = part.replace("FROM earliest_events p\n  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1",
                        """FROM (SELECT *, COUNT(*) OVER (PARTITION BY subject_id) AS ties FROM earliest_events) p
                           WHERE ties=1""")
    part += sql[sql.index("prescription_rows AS ("):sql.index("-- Patient-level classification")]
    part = part.replace("`physionet-data.mimiciv_3_1_hosp.prescriptions`", "prescriptions")
    part = part.replace("(SELECT r.sir FROM UNNEST(l.panel) r WHERE r.test_code=d.ast_code)",
                        "(SELECT r.value->>'$.sir' FROM JSON_EACH(l.panel) r WHERE r.value->>'$.test_code'=d.ast_code)")
    return "WITH " + part.replace("LOGICAL_OR(has_prescription_row)", "MAX(has_prescription_row)").rstrip().rstrip(",")


def verify():
    db = database()
    db.create_function("CONCAT", -1, lambda *vals: None if None in vals else "".join(map(str, vals)))
    db.executescript("""
        CREATE TABLE adult_icu_stays(subject_id,hadm_id,stay_id,intime,outtime);
        CREATE TABLE specimens(specimen_id,subject_id,hadm_id);
        CREATE TABLE target_rows(specimen_id,organism_code,isolate_number,test_code,test,sir,storetime,charttime);
        CREATE TABLE prescriptions(subject_id,hadm_id,starttime,stoptime,formulary_drug_cd,route,drug_type,drug);
        CREATE TABLE catalog(agent,ast_code,order_mode,formulary_code);
        INSERT INTO adult_icu_stays VALUES(1,11,101,6,20),(2,22,201,0,20),(3,33,301,0,20),(4,44,401,0,20);
        INSERT INTO specimens VALUES(901,1,11),(902,1,11),(903,2,22),(904,3,33),(905,4,44);
        INSERT INTO target_rows VALUES
          (901,80002,1,90028,'CEFEPIME','R',10,4),(901,80002,1,90028,'CEFEPIME','R',10,4),
          (901,80002,1,90028,'CEFEPIME','S',15,4),(901,80002,1,90028,'CEFEPIME','S',1,4),
          (901,80002,1,90018,'CEFTRIAXONE','S',12,4),(901,80002,1,90012,'GENTAMICIN','S',10,4),
          (901,80002,1,90012,'GENTAMICIN','R',10,4),(901,80002,2,90028,'CEFEPIME','S',11,4),
          (901,80004,1,90028,'CEFEPIME','S',13,4),(902,80002,1,90028,'CEFEPIME','S',14,4),
          (903,80002,1,90028,'CEFEPIME','S',10,4),(903,80002,2,90028,'CEFEPIME','S',10,4),
          (904,80002,1,90028,'CEFEPIME','S',20,4),(905,80002,1,90028,'CEFEPIME','S',0,0);
        INSERT INTO catalog VALUES('CEFEPIME',90028,'standard','CEF'),('GENTAMICIN',90012,'standard','GEN'),
          ('CEFTRIAXONE',90018,'standard','CTX'),('VANCOMYCIN',NULL,'standard','VAN');
        INSERT INTO prescriptions VALUES
          (1,11,4,12,'CEF','IV','MAIN','cef'),(1,11,10,13,'CEF','IV','MAIN','cef'),
          (1,11,5,10,'GEN','IV','MAIN','gen'),(1,11,1,9,'CTX','IV','MAIN','ctx'),
          (1,11,10,17,'VAN','IV','MAIN','van'),(1,99,8,14,'GEN','IV','MAIN','gen'),
          (1,11,5,NULL,'CTX','IV','MAIN','ctx'),(1,11,11,NULL,'GEN','IV','MAIN','gen');
    """)
    sql = local_dialect((SQL_DIR / "Q06_IV_prescription_susceptibility_matching.sql").read_text(encoding="utf-8-sig"))
    output = db.execute(sql + """ SELECT subject_id,organism_code,agent,sir,has_prescription_source,n_standard_order_rows,n_definite_order_rows,possible
                               FROM pairs ORDER BY subject_id,agent""")
    assert [tuple(r) for r in output] == [
        (1,80002,"CEFEPIME","R",1,2,2,0), (1,80002,"CEFTRIAXONE",None,1,2,0,1),
        (1,80002,"GENTAMICIN","CONFLICT",1,2,0,0), (1,80002,"VANCOMYCIN",None,1,1,1,0),
        (4,80002,None,None,0,0,0,0),
    ]
    print("Q06 temporal PASS: four fictional patients, specimen and isolate identity, tied index, ICU boundaries, order overlap and missing source.")


if __name__ == "__main__":
    verify()
