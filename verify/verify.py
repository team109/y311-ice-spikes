"""Verify seed,x,z columns using the official Java 26.4 server library and JDK 25."""
import argparse
import csv
import hashlib
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
GAME_HASH = "1f599a361965ad5026d7398d4109713217d0507e1b7b13acb8192a0a860279c7"
BUNDLE_HASH = "61082a6d523bb729ae1e775a0c3c74bdee576c27"
HEADER = ("seed,x,z,top_y,display_y,hit,above,structure,template,start_chunk_x,"
          "start_chunk_z,template_snow_y")


def columns(lines):
    """Accept raw scanner rows, verification CSV and the live hits CSV."""
    groups = {}
    indexes = (0, 1, 2)
    for n, raw in enumerate(lines, 1):
        line = raw.lstrip("\ufeff").split("#",1)[0].strip()
        if not line:
            continue
        parts = line.split()
        if "," in "".join(parts[:3]):
            parts = next(csv.reader([line], skipinitialspace=True))
        if parts and parts[0].strip().lower() == "seed":
            header = [key.strip().lower() for key in parts]
            try:
                indexes = tuple(header.index(key) for key in ("seed", "x", "z"))
            except ValueError:
                raise SystemExit(f"Missing seed, x or z column at line {n}") from None
            continue
        try:
            seed, x, z = (int(parts[i]) for i in indexes)
            if not (-(1<<63) <= seed < 1<<64 and -30000000 <= x < 30000000 and -30000000 <= z < 30000000):
                raise ValueError()
        except (ValueError, IndexError):
            raise SystemExit(f"Invalid seed x z at line {n}: {raw.rstrip()}") from None
        if seed >= 1<<63:
            seed -= 1<<64
        groups.setdefault(seed,[]).append(f"{seed} {x} {z}\n")
    return list(groups.values())


def libraries(args, work):
    if args.bundle:
        if hashlib.sha1(args.bundle.read_bytes()).hexdigest() != BUNDLE_HASH:
            raise SystemExit("Expected Mojang's Java 26.4 server.jar")
        jars = []
        with zipfile.ZipFile(args.bundle) as z:
            for kind in ("versions","libraries"):
                for row in z.read(f"META-INF/{kind}.list").decode().splitlines():
                    digest, _, path = row.split("\t")
                    data = z.read(f"META-INF/{kind}/{path}")
                    if hashlib.sha256(data).hexdigest()!=digest:
                        raise SystemExit(f"Invalid bundled component {path}")
                    dst = work / f"{len(jars)}.jar"
                    dst.write_bytes(data)
                    jars.append(dst)
    else:
        cache = args.cache.resolve()
        game = cache / "game.jar"
        jars = [game, *sorted(p for p in cache.glob("*.jar") if p.name not in ("game.jar","server.jar"))]
    if not jars or not jars[0].is_file() or hashlib.sha256(jars[0].read_bytes()).hexdigest()!=GAME_HASH:
        raise SystemExit("Missing or incorrect game.jar. Supply --bundle server.jar")
    return os.pathsep.join(map(str,[work,*jars]))


def jdk():
    home = os.getenv("JAVA_HOME")
    paths = [str(Path(home) / "bin"), None] if home else [None]
    for path in paths:
        javac = shutil.which("javac", path=path)
        if not javac:
            continue
        compiler = Path(javac).resolve()
        java = shutil.which("java", path=str(compiler.parent))
        version = subprocess.run([compiler, "-version"], capture_output=True)
        if java and not version.returncode and re.search(
            rb"\bjavac 25\b", version.stdout + version.stderr
        ):
            return java, compiler
    raise SystemExit("Set JAVA_HOME or PATH to a full JDK 25 installation.")


def offset(value):
    try:
        dx,dz = map(int,value.split(","))
        if not 1 <= max(abs(dx),abs(dz)) <= 8:
            raise ValueError
    except ValueError:
        raise argparse.ArgumentTypeError("Expected dx,dz chunk offset at distance 1 to 8") from None
    return str(dx),str(dz)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("input",nargs="?",default="-",help="Whitespace or CSV input, '-' for stdin")
    p.add_argument("--min-y",type=int,default=310,help="Minimum packed-ice block Y (inclusive)")
    p.add_argument("--hits-only",action="store_true")
    p.add_argument("--column",action="store_true",help="Append block changes along the full column")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--approach",type=offset,action="append",default=[],metavar="DX,DZ",
                      help="Load FULL neighbors first, in chunk offsets. Repeatable, e.g. --approach=-2,0")
    mode.add_argument("--player",action="store_true",help="Use an in-process tracked player to load the target")
    mode.add_argument("--move",action="store_true",help="Approach from four chunks west using player tracking")
    jars = p.add_mutually_exclusive_group(required=True)
    jars.add_argument("--cache",type=Path,help="Directory of game.jar + dependency jars")
    jars.add_argument("--bundle",type=Path,help="Official 26.4 server.jar, unpacked temporarily")
    args = p.parse_args()
    if args.input=="-":
        groups=columns(sys.stdin)
    else:
        with open(args.input,encoding="utf-8-sig") as f:
            groups=columns(f)
    print(HEADER + (",column" if args.column else ""),flush=True)
    if not groups:
        return
    with tempfile.TemporaryDirectory(prefix="check-",dir=Path.cwd()) as tmp:
        work = Path(tmp)
        cp = libraries(args,work)
        java, javac = jdk()
        build = subprocess.run([javac,"-encoding","UTF-8","-cp",cp,"-d",work,HERE/"Verify264.java"],cwd=work)
        if build.returncode:
            raise SystemExit(build.returncode)
        cmd = [java,"-cp",cp,"Verify264",str(args.min_y)]
        if args.column:
            cmd.insert(1,"-Dcolumn=true")
        for pair in args.approach:
            cmd.extend(pair)
        if args.player or args.move:
            cmd.append("move" if args.move else "player")
        for i in range(0,len(groups),16):
            batch = groups[i:i+16]
            with tempfile.TemporaryDirectory(dir=work) as world:
                wd = Path(world)
                (wd/"columns.txt").write_text("".join(s for g in batch for s in g),encoding="ascii")
                run = subprocess.run(cmd,cwd=wd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
                if run.returncode:
                    sys.stderr.buffer.write(run.stdout[-6000:])
                    raise SystemExit(run.returncode)
                rows = (wd/"result.csv").read_text(encoding="utf-8").splitlines()
                if args.move:
                    sys.stderr.write((wd/"move.log").read_text(encoding="utf-8"))
                if len(rows)!=sum(map(len,batch)):
                    raise SystemExit("Incomplete vanilla run")
                for row in rows:
                    if not args.hits_only or row.split(",")[5]=="1":
                        print(row)
                sys.stdout.flush()


if __name__ == "__main__":
    main()
