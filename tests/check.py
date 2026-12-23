"""Check the H52 scanner's input, batching, reproducibility and previous H52 coordinates."""
from pathlib import Path
import subprocess as sp
root=Path(__file__).resolve().parent.parent
def run(*args,fail=False):
    p=sp.run(["./build/tannery",*map(str,args)],cwd=root,capture_output=True,text=True)
    assert bool(p.returncode)==fail, p.stderr
    return p.stdout.splitlines()
def data(a):
    return [x for x in a if x and not x.startswith("#")]
def xyz(a):
    return {tuple(map(int,x.split()[:3])) for x in data(a)}
seedfile="tests/locations.txt"
known={tuple(map(int,row.split()[:3])):int(row.split()[-1]) for row in (root/seedfile).read_text().splitlines()}
assert len(known)==459
for g in (309,310):
    a=["--seeds",seedfile,"--goal",g]
    rows=run(*a)
    assert rows
    assert rows==run(*a,"--threads",1,"--batch",83)
    b=run(*a,"--batch",105,"--markers",100)
    assert data(b)==rows
    assert [x for x in b if x.startswith("#")]==[f"# done {i}" for i in range(100,401,100)]
    assert xyz(run(*a,"--attempts",1))==xyz([r for r in rows if r.split()[-1]=="1"])
    for r in rows:
        v=r.split()
        assert len(v)==13 and int(v[4])==52 and int(v[5])>=g-1 and int(v[8])==6
        assert abs(int(v[1])-int(v[6]))==abs(int(v[2])-int(v[7]))==3
    keys=xyz(rows)
    print("Y",g,"old_positions",len(keys&known.keys()),"eligible",sum(known[k]>=g-58 for k in keys&known.keys()),
          "of",sum(v>=g-58 for v in known.values()))
for bad in [(0,0),(-2,30,"--reach",70),(2**63-1,2),(7,11,"--band",2),(1,2,"--goal",313)]:
    run(*bad,fail=True)
sample=run(-400000,800000,"--goal",309)
assert sample==run(-400000,400000,"--goal",309)+run(0,400000,"--goal",309)

# Regression for the second ice-spike placement on a snowy tannery roof.
target = 3143662758199079
rows = run(target, 1)
assert (target, 14144250, -15338345) in xyz(rows)
assert rows == run(target, 1, "--goal", 311, "--phase-file", "build/phase95.bin",
    "--rank", 6, "--early", 2.5, "--coarse", 1.11, "--peak", 1.19,
    "--weather", 2, "--radius", 13, "--mass", 2, "--reach", 38)

print("GPU checks passed")
