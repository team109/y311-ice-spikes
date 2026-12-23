"""Search a seed interval until vanilla confirms a Y311 column or the range ends."""

import argparse
import csv
import os
import subprocess
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path
from queue import Queue
from threading import Thread

from verify.verify import jdk, libraries

ROOT = Path(__file__).resolve().parent
SCANNER = ROOT / "build" / "tannery"
MIN_BLOCK_Y = 310


def intervals(start, count, workers):
    """Split a signed 64-bit interval without dropping the remainder."""
    if not (0 < workers <= count < 2**63 and -(2**63) <= start <= 2**63 - count):
        raise ValueError("Expected a signed 64-bit interval with at least one seed per device")
    size, extra = divmod(count, workers)
    result = []
    for index in range(workers):
        length = size + (index < extra)
        result.append((start, length))
        start += length
    return result


def stop(proc):
    """Reap a worker even on early success or interruption."""
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def forward(stream, index, events):
    try:
        for line in stream:
            if line.strip() and not line.startswith("#"):
                events.put((index, line))
    except (OSError, UnicodeError) as error:
        events.put((index, error))
    finally:
        events.put((index, None))


def candidates(args, devices, ranges, stack):
    """Merge sparse scanner streams while preserving per-worker ordering."""
    events = Queue()
    workers = []
    for index, (device, (start, count)) in enumerate(zip(devices, ranges, strict=True)):
        env = os.environ.copy()
        if device is not None:
            env["CUDA_VISIBLE_DEVICES"] = device
        cmd = [SCANNER, str(start), str(count), "--markers", str(args.markers)]
        if args.batch is not None:
            cmd.extend(["--batch", str(args.batch)])
        log = stack.enter_context((args.out / f"scan-{index}.log").open("w"))
        proc = subprocess.Popen(
            cmd, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=log
        )
        workers.append(proc)
        reader = Thread(target=forward, args=(proc.stdout, index, events), daemon=True)
        # ExitStack runs in reverse order. Stop the producer before joining the reader.
        stack.callback(proc.stdout.close)
        stack.callback(reader.join)
        stack.callback(stop, proc)
        reader.start()

    remaining = len(workers)
    while remaining:
        index, row = events.get()
        if isinstance(row, Exception):
            raise row
        if row is None:
            if workers[index].wait():
                raise RuntimeError(f"Scanner failed. See scan-{index}.log")
            remaining -= 1
        else:
            yield row


def reply(service, log):
    """Vanilla can add a logging prefix to the layout protocol."""
    for line in service.stdout:
        message = line.rstrip().rpartition("@")[2]
        if message in ("ready", "miss") or message.startswith("roof "):
            return message
        log.write(line)
    raise RuntimeError("Layout service closed unexpectedly. See verify.log")


def confirm(runtime, work, row, log):
    """Generate one candidate in a fresh world and verify its coordinates."""
    seed, x, z = row.split()[:3]
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        folder = Path(tmp)
        (folder / "columns.txt").write_text(f"{seed} {x} {z}\n", encoding="ascii")
        subprocess.run(
            [*runtime, "Verify264", str(MIN_BLOCK_Y)],
            cwd=folder, stdout=log, stderr=subprocess.STDOUT, check=True,
        )
        with (folder / "result.csv").open(encoding="utf-8") as data:
            (result,) = csv.reader(data)
        if len(result) < 6 or result[:3] != [seed, x, z] or result[5] not in ("0", "1"):
            raise RuntimeError("Mismatched vanilla result")
        if result[5] == "1" and int(result[3]) >= MIN_BLOCK_Y:
            return [seed, x, result[3], z]
    return None


def search(args, devices, ranges):
    java, javac = jdk()
    if not SCANNER.is_file():
        raise SystemExit("Build the scanner with make first")
    args.out.mkdir(parents=True)
    with ExitStack() as stack:
        work = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=args.out)))
        classpath = libraries(args, work)
        sources = sorted((ROOT / "verify").glob("*.java"))
        subprocess.run(
            [javac, "-encoding", "UTF-8", "-cp", classpath, "-d", work, *sources],
            cwd=work, check=True,
        )
        runtime = [java, "-cp", classpath]
        log = stack.enter_context((args.out / "verify.log").open("w", buffering=1))
        service = subprocess.Popen(
            [*runtime, "Live311"], cwd=work, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=log, text=True,
        )
        stack.callback(service.stdout.close)
        stack.callback(service.stdin.close)
        stack.callback(stop, service)
        if reply(service, log) != "ready":
            raise RuntimeError("Expected layout service handshake")

        output = stack.enter_context(
            (args.out / "hits.csv").open("w", encoding="ascii", newline="", buffering=1)
        )
        writer = csv.writer(output, lineterminator="\n")
        writer.writerow(["seed", "x", "packed_ice_y", "z"])
        for row in candidates(args, devices, ranges, stack):
            service.stdin.write(row)
            service.stdin.flush()
            answer = reply(service, log)
            if answer == "miss":
                continue
            if not answer.startswith("roof "):
                raise RuntimeError("Unexpected layout response")
            hit = confirm(runtime, work, row, log)
            if hit:
                writer.writerow(hit)
                print("Confirmed", *hit, flush=True)
                return "confirmed"
    return "exhausted"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("start", type=int)
    parser.add_argument("count", type=int, help="Total seeds across all devices")
    parser.add_argument("--bundle", type=Path, required=True, help="Official 26.4 server bundle")
    parser.add_argument("--out", type=Path, required=True, help="New run directory")
    parser.add_argument("--batch", type=int)
    parser.add_argument("--markers", type=int, default=0, help="Per-worker progress interval")
    parser.add_argument("--devices", help="Comma-separated CUDA IDs or UUIDs")
    args = parser.parse_args()
    args.out = args.out.resolve()
    devices = [None] if args.devices is None else [d.strip() for d in args.devices.split(",")]
    if "" in devices or len(set(devices)) != len(devices):
        parser.error("Expected unique nonempty device identifiers")
    if args.markers < 0 or (args.batch is not None and not 1 <= args.batch <= 8_000_000):
        parser.error("Invalid marker interval or batch size")
    try:
        ranges = intervals(args.start, args.count, len(devices))
    except ValueError as error:
        parser.error(str(error))
    if args.out.exists():
        parser.error("Output directory already exists")
    status = search(args, devices, ranges)
    (args.out / "done").write_text(status + "\n", encoding="ascii")
    print(status, file=sys.stderr)


if __name__ == "__main__":
    main()
