"""Independent Q10 fixtures at the level of rows in all four MIMIC source tables."""
from pathlib import Path
import re
import sqlite3

SQL_DIR = Path(__file__).resolve().parents[1] / 'analysis' / 'sql'
SQL_PATH = SQL_DIR / 'Q10_independent_reproduction.sql'
EC, KP, OTHER=80002,80004,81888
C,X,G=90028,90018,90012
NAMES={EC:'ESCHERICHIA COLI',KP:'KLEBSIELLA PNEUMONIAE',OTHER:'ANOTHER ORGANISM'}
DRUGS={C:('CEFEPIME','CEFE1I'),X:('CEFTRIAXONE','CEFR1I'),G:('GENTAMICIN','GENT80I')}

class CountIf:
    """SQLite equivalent of BigQuery COUNTIF for a populated input group."""
    def __init__(self):
        self.total = 0

    def step(self, condition):
        self.total += bool(condition)

    def finalize(self):
        return self.total

def engine():
    db=sqlite3.connect(':memory:')
    db.row_factory=sqlite3.Row
    db.create_function('IF',3,lambda b,x,y:x if b else y)
    db.create_function('CONCAT',-1,lambda *v:''.join(map(str,v)) if None not in v else None)
    db.create_function('REGEXP_CONTAINS',2,lambda t,p: bool(re.search(p,t)) if t is not None else None)
    db.create_aggregate('COUNTIF',1,CountIf)
    db.executescript("""
      CREATE TABLE patients(subject_id INTEGER,anchor_age INTEGER,anchor_year INTEGER);
      CREATE TABLE icustays(subject_id INTEGER,hadm_id INTEGER,stay_id INTEGER,intime REAL,outtime REAL);
      CREATE TABLE microbiologyevents(micro_specimen_id INTEGER,subject_id INTEGER,hadm_id INTEGER,charttime REAL,
          storetime REAL,org_itemid INTEGER,isolate_num INTEGER,org_name TEXT,
          ab_itemid INTEGER,ab_name TEXT,interpretation TEXT,spec_itemid INTEGER);
      CREATE TABLE prescriptions(subject_id INTEGER,hadm_id INTEGER,starttime REAL,stoptime REAL,
          drug TEXT,formulary_drug_cd TEXT,route TEXT,drug_type TEXT);
    """)
    return db

def setup(db):
    cases={}
    def micro(i,tid=C,sir='S',res=10,iso=1,species=None,spec=None,chart=1,**kw):
        sp=species if species is not None else (EC if i%2 else KP)
        db.execute("INSERT INTO microbiologyevents VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
           (10*i+1 if spec is None else spec,i,kw.get('adm',i*10),chart,res,sp,iso,kw.get('org_name',NAMES.get(sp)),
            tid,kw.get('ab_name',DRUGS.get(tid,(None,''))[0]),sir,kw.get('spec_itemid',70012)))
    def rx(i,tid=C,begin=5,end=20,route='IV',kind='MAIN',**kw):
        name,form=DRUGS.get(tid,(tid,tid))
        db.execute("INSERT INTO prescriptions VALUES (?,?,?,?,?,?,?,?)",
           (i,kw.get('adm',i*10),begin,end,kw.get('drug',name),kw.get('form',form),route,kind))
    def patient(i,desc,cat,age=50,end=80):
        db.execute('INSERT INTO patients VALUES (?,?,?)',(i,age,2020))
        db.execute('INSERT INTO icustays VALUES (?,?,?,?,?)',(i,10*i,100*i,0,end))
        cases[i]=(desc,cat)
    patient(1,'eligible duplicate S with co-isolated organism and later mono sample',1)
    micro(1);micro(1);micro(1,tid=None,sir=None,res=None,species=OTHER)
    micro(1,res=22,spec=1999);rx(1);rx(1,begin=9,end=26)
    patient(2,'S on prescription for other admission only',4)
    micro(2);rx(2,adm=999);rx(2,tid='other',route='PO')
    patient(3,'one agent has an R result and another is untested',3)
    micro(3,sir='R');rx(3);rx(3,tid='VANC1I')
    patient(4,'first target tied on isolate number; no fallback',None)
    micro(4,iso=1);micro(4,iso=2);micro(4,res=35,spec=404);rx(4)
    patient(5,'first target tied on species; no fallback',None)
    micro(5,species=KP);micro(5,species=EC);micro(5,res=25,spec=511);rx(5)
    patient(6,'ICU boundary exactly at exit',None,end=10);micro(6);rx(6)
    patient(7,'order starts exact time, ICU boundary at entry',1)
    micro(7,res=0,chart=-4);rx(7,begin=0)
    patient(8,'active window excludes exact stop; future AST S unavailable',3)
    micro(8,tid=X,sir='R');micro(8,res=12);rx(8);rx(8,tid=X,begin=-1,end=10)
    patient(9,'only possible S',5);micro(9);rx(9,begin=2,end=None)
    patient(10,'no prescription records',5);micro(10)
    patient(11,'all prescribed R',2);micro(11,sir='R');rx(11)
    patient(12,'class 3 with S/R conflict at same time',3);micro(12);micro(12,sir='R');rx(12)
    patient(13,'uncoded additional organism name',1);micro(13);micro(13,tid=None,sir=None,org_name='UNKNOWN ORGANISM',species=OTHER)
    db.execute("UPDATE microbiologyevents SET org_itemid=NULL WHERE subject_id=13 AND org_name='UNKNOWN ORGANISM'");rx(13)
    patient(14,'same species other isolate no AST',1);micro(14);micro(14,iso=2,tid=None,sir=None);rx(14)
    patient(15,'positive label conflicts within same coded isolate',None);micro(15);micro(15,org_name='DIFFERENT TARGET');rx(15)
    patient(16,'two ICU intervals overlap',None);micro(16);rx(16)
    db.execute("INSERT INTO icustays VALUES (16,160,1609,2,15)")
    patient(17,'minors',None,age=17);micro(17);rx(17)
    patient(18,'species code and test name coded mismatch',None);micro(18,ab_name='GENTAMICIN');rx(18)
    patient(19,'no valid laboratory time',None);micro(19,res=0);rx(19)
    patient(20,'lowest time outside ICU precedes later S',None);micro(20,res=-2,chart=-4);micro(20,res=14,chart=-4);rx(20)
    patient(21,'only possible extra already certain S',1);micro(21);rx(21);rx(21,route='PB')
    patient(22,'certain R + uncertain AMP',5);micro(22,sir='R');rx(22);rx(22,tid='AMP',kind='BASE')
    patient(23,'invalid specimen attribution multiple times',None);micro(23);micro(23,chart=6);rx(23)
    patient(24,'MD code PB/route protocol restricted',5);micro(24);rx(24,form='CEFE1000GC')
    patient(25,'order before ICU, remains active',1);micro(25);rx(25,begin=-4)
    patient(26,'same specimen linked to two admissions',None);micro(26);micro(26,adm=999);rx(26)
    patient(27,'false positive nonblood',None);micro(27,spec_itemid=70013);rx(27)
    patient(28,'first S for other sample before order; no borrowing',3)
    micro(28,tid=X,sir='I',spec=2801);micro(28,spec=2802,res=22);rx(28)
    return cases

def dialect(db,sql):
    # Materialize the exact fixed catalogs in SQLite. The 15 eligible drugs must agree with Q06.
    entries=re.findall(r"STRUCT\((\d+)(?: AS test_id)?, '([^']+)'(?: AS test_label)?, '([^']*)'(?: AS formulary_codes)?\)",sql)
    assert len(entries)==20
    assert sum(bool(x[2]) for x in entries)==15
    q06=(SQL_DIR / 'Q06_IV_prescription_susceptibility_matching.sql').read_text(encoding='utf-8-sig')
    expect=set()
    for code,forms in re.findall(r"STRUCT\('[^']+', (\d+), 'standard', '([^']+)'\)",q06):
        expect.update((int(code),f) for f in forms.split())
    actual={(int(code),f) for code,drug,forms in entries for f in forms.split()}
    assert actual==expect, (actual-expect,expect-actual)
    ref_ast={(c,d) for c,d in re.findall(r"'(\d{5}) ([A-Z/]+)'",q06)}
    assert {(code,label) for code,label,forms in entries}==ref_ast
    db.execute("CREATE TABLE test_dictionary(test_id INTEGER,test_label TEXT,formulary_codes TEXT)")
    db.executemany("INSERT INTO test_dictionary VALUES (?,?,?)",entries)
    db.create_function('YEAR_SYNTHETIC',1,lambda _:2020)
    part="WITH micro AS ("+sql.split('), micro AS (',1)[1]
    part=re.sub(r"`physionet-data\.mimiciv_3_1_(?:hosp|icu)\.(\w+)`",r"\1",part)
    part=part.replace("EXTRACT(YEAR FROM i.intime)","YEAR_SYNTHETIC(i.intime)")
    part=part.replace("SELECT e.* FROM eligible_events e\n  QUALIFY index_time=MIN(index_time) OVER(PARTITION BY subject_id)",
        "SELECT e.* FROM (SELECT *,MIN(index_time) OVER(PARTITION BY subject_id) AS first_ref FROM eligible_events) e WHERE index_time=first_ref")
    part=part.replace("SELECT p.* FROM earliest_events p QUALIFY COUNT(*) OVER(PARTITION BY subject_id)=1",
        "SELECT p.* FROM (SELECT *,COUNT(*) OVER(PARTITION BY subject_id) AS tied FROM earliest_events) p WHERE tied=1")
    part=part.replace("CROSS JOIN UNNEST(SPLIT(d.formulary_codes,' ')) product_code",
        """CROSS JOIN json_each('["' || REPLACE(d.formulary_codes,' ','","') || '"]') AS f""")
    part=part.replace("=product_code\n", "=f.value\n").replace("WHERE product_code<>''","WHERE f.value<>''")
    st,en=part.index("  SELECT IF(GROUPING"),part.index("), expected_counts AS (")
    group=part[st:en]
    group1=group.replace("IF(GROUPING(organism_code)=1,'TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae'))", "'TOTAL'").replace(" GROUP BY GROUPING SETS ((),(organism_code))","")
    group2=group.replace("IF(GROUPING(organism_code)=1,'TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae'))", "IF(organism_code=80002,'E. coli','K. pneumoniae')").replace(" GROUP BY GROUPING SETS ((),(organism_code))", " GROUP BY organism_code")
    part=part[:st]+group1+"UNION ALL\n"+group2+part[en:]
    a,b=part.index('  SELECT * FROM UNNEST([STRUCT('),part.index('])\n)\nSELECT a.study_group')
    expectations=re.findall(r"STRUCT\('([^']+)'(?: AS study_group)?,(\d+)(?: AS ref_n)?,(\d+)(?: AS ref_s)?\)",part[a:b])
    assert len(expectations)==3
    part=part[:a]+"  "+" UNION ALL ".join(f"SELECT '{gr}' AS study_group,{n} AS ref_n,{s} AS ref_s" for gr,n,s in expectations)+part[b+2:]
    part=part.replace('o.* EXCEPT(study_group)', 'o.n,o.with_s,o.duplicate_patients,o.n_mono,o.s_mono,o.n_multiple,o.s_multiple,o.n_uncertain_specimens')
    return part

def full_expected_shape(db):
    # All 162 are invented here; populate two species matching the frozen source totals solely
    # to exercise the true and false sides of each SQL control. No private IDs involved.
    for table in ['microbiologyevents','icustays','prescriptions','patients']: db.execute('DELETE FROM '+table)
    for pid in range(1,163):
        sp=EC if pid<=106 else KP
        k=pid if sp==EC else pid-106
        n_pos=94 if sp==EC else 46
        n_multi_s=9 if sp==EC else 6
        is_s=k<=n_pos
        is_multi=k<=n_multi_s or k==n_pos+1
        db.execute("INSERT INTO patients VALUES (?,?,?)", (pid,55,2020))
        db.execute("INSERT INTO icustays VALUES (?,?,?,?,?)",(pid,pid,pid,0,15))
        db.execute("INSERT INTO microbiologyevents VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",(pid,pid,pid,1,10,sp,1,NAMES[sp],C,'CEFEPIME','S' if is_s else 'R',70012))
        if is_multi:
            db.execute("INSERT INTO microbiologyevents VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",(pid,pid,pid,1,10,OTHER,1,NAMES[OTHER],None,None,None,70012))
        db.execute("INSERT INTO prescriptions VALUES (?,?,?,?,?,?,?,?)",(pid,pid,3,21,'CEFEPIME','CEFE1I','IV','MAIN'))

def verify():
    db=engine(); cases=setup(db)
    sql=dialect(db,SQL_PATH.read_text(encoding='utf-8-sig'))
    rows=db.execute(sql.split('), observed_counts AS (',1)[0]+') SELECT * FROM cases').fetchall()
    wanted_ids={pid for pid,(_,status) in cases.items() if status is not None}
    assert {r['subject_id'] for r in rows}==wanted_ids,({r['subject_id'] for r in rows},wanted_ids)
    for r in rows:
        i=r['subject_id']
        assert r['with_s']==(cases[i][1]==1), (i,dict(r),cases[i])
        assert r['specimen_composition']==('uncertain_composition' if i==13 else 'multiple_organism_codes' if i==1 else 'mono'),(i,dict(r))
    agg=db.execute(sql).fetchall()
    assert len(agg)==3 and all(not x['check_passed'] for x in agg)
    assert agg[0]['duplicate_patients']==0 and agg[0]['n']==len(wanted_ids)
    full_expected_shape(db)
    agg=db.execute(sql).fetchall()
    assert len(agg)==3 and all(x['check_passed']==1 for x in agg),list(map(dict,agg))
    db.execute('DELETE FROM microbiologyevents WHERE org_itemid=?',(KP,))
    missing=db.execute(sql).fetchall()
    assert len(missing)==3 and [(r['study_group'],r['check_passed']) for r in missing]==[('TOTAL',0),('E. coli',1),('K. pneumoniae',0)]
    print(f"Q10: all {len(cases)} clinical fixtures (including {len(cases)-len(wanted_ids)} excluded); 20 AST codes and all {len({(d,f) for d,v,ff in db.execute('select * from test_dictionary') for f in ff.split()})} formulary mappings agree with Q06. Exact 162 synthetic records and missing-species regression passed; SQLite adaptation of four source tables to 3 control rows.")

if __name__=='__main__': verify()
