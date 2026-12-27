#!/usr/bin/env python3
"""Collect airBench guest results, or compare two saved runs on the same machine."""
import argparse
import html
import json
import math
from pathlib import Path
import platform
import re
import statistics
import sys


def validate(run):
    """Reject partial/corrupt serial output before treating it as a baseline."""
    if run["schema"] != 1 or run["profile"] not in ("quick", "standard"):
        raise ValueError("unsupported airBench format")
    for key in ("arch", "cpu", "filesystem", "kernel", "revision", "compiler"):
        if not isinstance(run[key], str) or not run[key].strip():
            raise ValueError(f"missing {key}")
    for key in ("cpus", "workers", "memory_mib", "used_mib", "started"):
        if type(run[key]) is not int or run[key] < 0:
            raise ValueError(f"invalid {key}")
    if not (run["cpus"] and 1 <= run["workers"] <= 32 and run["memory_mib"]
            and math.isfinite(run["uptime_s"]) and run["uptime_s"] >= 0):
        raise ValueError("invalid system information")
    ids = set()
    for row in run["results"]:
        if not all(isinstance(row[k], str) and row[k] for k in ("id", "name", "category", "unit")):
            raise ValueError("missing workload information")
        if row["id"] in ids or type(row["lower"]) is not bool:
            raise ValueError("duplicate or malformed workload")
        ids.add(row["id"])
        samples = row["samples"]
        if len(samples) != (5 if run["profile"] == "quick" else 7) or not all(
                type(x) in (float, int) and math.isfinite(x) and x > 0 for x in samples):
            raise ValueError("invalid samples")
        median = statistics.median(samples)
        mad = statistics.median(abs(x - median) for x in samples)
        # Values are rounded separately to ten significant figures in the guest.
        if (not math.isclose(row["median"], median) or row["mad"] < 0
                or not math.isclose(row["mad"], mad, abs_tol=median * 2e-9)):
            raise ValueError("inconsistent summary statistics")
    if not ids:
        raise ValueError("empty run")
    return run


def from_serial(path):
    log = path.read_text(errors="replace")
    lines = [line.removeprefix("AIRBENCH ") for line in log.splitlines()
             if line.startswith("AIRBENCH ")]
    if not lines:
        raise ValueError("no guest measurements")
    run = validate(json.loads("\n".join(lines)))
    # Losing a whole serial line can leave syntactically valid JSON. CI always
    # requests the full schema-1 suite, whereas saved runs may use --test.
    if run["profile"] != "quick" or len(run["results"]) != 14:
        raise ValueError("incomplete guest suite")
    boot = re.search(r"boot: firmware (\d+) ms, boot loader (\d+) ms before the kernel", log)
    if boot:
        run["firmware_ms"], run["loader_ms"] = map(int, boot.groups())
    return run


def configuration(run):
    return (tuple(run[k] for k in ("schema", "profile", "arch", "cpu", "cpus", "workers",
                                    "memory_mib", "filesystem", "kernel")),
            sorted((r["id"], r["unit"], r["lower"]) for r in run["results"]))


def speed(row, old):
    ratio = row["median"] / old["median"]
    return 1 / ratio if row["lower"] else ratio


def relative_mad(row):
    return row["mad"] / row["median"]


def esc(value):
    return html.escape(str(value))


def label(build):
    if "file" in build:
        return esc(build["file"])
    return esc(build["haiku"]["commit"][:10] + " · " + build["built"])


def section(boot, build, history):
    run = build["boots"][boot]
    matches = [b for b in history if boot in b["boots"]
               and configuration(b["boots"][boot]) == configuration(run)]
    refs = [{r["id"]: r for r in b["boots"][boot]["results"]} for b in matches]
    rows = run["results"]
    scores = [100 * statistics.geometric_mean(speed(r, ref[r["id"]]) for r in rows)
              for ref in refs]
    score = f"{scores[0]:.1f}" if scores else "Baseline"
    out = [f'<section><h2>{esc(boot)} <strong>{score}</strong></h2>',
           f'<p>{esc(run["cpu"])} · {esc(run["arch"])} · {run["cpus"]} CPUs · '
           f'{run["workers"]} workers · {esc(run["filesystem"])} · {esc(run["profile"])}<br>'
           f'{esc(run["kernel"])} · {esc(run["revision"])} · GCC {esc(run["compiler"])}<br>'
           f'At start: {run["used_mib"]:,} / {run["memory_mib"]:,} MiB in use · '
           f'{run["uptime_s"]:.2f} s kernel uptime']
    if "firmware_ms" in run:
        out.append(f' · firmware {run["firmware_ms"]} ms · loader {run["loader_ms"]} ms')
    out.append("</p>")
    if matches:
        out.append(f'<p>Reference (100) · {label(matches[0])}</p>')
        before = matches[0]
        old_run = before["boots"][boot]
        out.append(f'<p>Reference system · {esc(old_run["revision"])} · '
                   f'GCC {esc(old_run["compiler"])} · {old_run["used_mib"]:,} MiB in use · '
                   f'{old_run["uptime_s"]:.2f} s kernel uptime</p>')
        if "image_bytes" in before and "image_bytes" in build:
            out.append(f'<details><summary>Image size change · '
                       f'{build["image_bytes"] - before["image_bytes"]:+,} bytes</summary>')
            for name, size in build.get("binary_bytes", {}).items():
                if name in before.get("binary_bytes", {}):
                    delta = size - before["binary_bytes"][name]
                    out.append(f'<p>{esc(name)} · {size:,} bytes ({delta:+,})</p>')
            if before.get("toolchain") != build.get("toolchain"):
                out.append('<p>Reference toolchain</p><pre>'
                           + esc(json.dumps(before.get("toolchain"), indent=2)) + '</pre>')
            out.append("</details>")
        if len(matches) > 1:
            out.append("<details><summary>Current speed index against earlier builds</summary>")
            for previous, index in zip(matches, scores):
                out.append(f"<p>{label(previous)} · {index:.1f}</p>")
            out.append("</details>")
    else:
        out.append("<p>No matching earlier run. These measurements establish a baseline.</p>")
    out.append('<div><table><thead><tr><th>Group</th><th>Workload</th><th>Median</th>'
               '<th>Unit</th><th>MAD</th><th>Reference</th><th>Speed</th></tr></thead><tbody>')
    for r in rows:
        previous = delta = "—"
        style = ""
        if refs:
            old = refs[0][r["id"]]
            change = speed(r, old) - 1
            previous = f'{old["median"]:,.3f}'
            delta = f"{change:+.1%}"
            if abs(change) >= max(.1, 3 * relative_mad(r), 3 * relative_mad(old)):
                style = ' class="up"' if change > 0 else ' class="down"'
                delta += " *"
        out.append(f'<tr><td>{esc(r["category"])}</td><td>{esc(r["name"])}</td>'
                   f'<td>{r["median"]:,.3f}</td><td>{esc(r["unit"])}</td>'
                   f'<td>{relative_mad(r):.1%}</td><td>{previous}</td>'
                   f'<td{style}>{delta}</td></tr>')
    return "".join(out) + "</tbody></table></div></section>"


HEADER = """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>airBench · Performance report</title>
<style>
body{margin:2rem auto;padding:0 1rem;max-width:62rem;background:#eef3f7;color:#183044;
font:1rem/1.55 system-ui,sans-serif;font-variant-numeric:tabular-nums}
section,header{background:white;padding:1.4rem;border-radius:1rem;margin:1.2rem 0}
h1,h2,p{margin:0 0 .6rem}h2{display:flex;justify-content:space-between}
strong,a{color:#075e9a}summary{cursor:pointer}pre,div{overflow:auto}
table{font-size:.92rem;width:100%;border-collapse:collapse;white-space:nowrap}
td,th{border-bottom:1px solid #dde5ea;padding:.45rem;text-align:right}
th{background:#e8f2fc}tr>:nth-child(-n+2),tr>:nth-child(4){text-align:left}
.up{color:#006c46;background:#def8ea}.down{color:#973014;background:#ffede0}
</style><body><h1>airBench</h1><header>"""


def report(build, history):
    out = [HEADER, f'<h2>{esc(build["target"])} · {label(build)}</h2>']
    if "toolchain" in build:
        out.append('<p>QEMU · <a href="airbench.json">Raw samples</a> · '
                   '<a href="manifest.json">Image manifest</a></p>'
                   '<p>Measurements start after input_server responds. Host load and emulation '
                   'can move these numbers. Confirm changes on physical hardware.</p>')
        details = {k: build.get(k) for k in ("image_bytes", "binary_bytes", "toolchain")}
        out.append('<details><summary>Build sizes and compiler settings</summary><pre>'
                   + esc(json.dumps(details, indent=2)) + '</pre></details>')
    out.append("<p>Higher speed is better. The index is the geometric mean of speed ratios "
               "across workloads, with latency ratios inverted. MAD shows the median absolute "
               "deviation relative to the median.</p><p>* Review changes of at least 10% and "
               "three times both relative MADs. This is a heuristic. Repeat to confirm.</p></header>")
    out.extend(section(name, build, history) for name in build["boots"])
    return "\n".join(out) + "</body></html>\n"


INVALID = (OSError, ValueError, TypeError, KeyError, OverflowError)


def collect(directory, root, boots):
    directory = directory.resolve()
    manifest = json.loads((directory / "manifest.json").read_text())
    build = {key: manifest[key] for key in ("haiku", "target", "built", "image_bytes",
                                            "binary_bytes", "toolchain") if key in manifest}
    build["host"] = platform.node()
    build["boots"] = {}
    for i, name in enumerate(boots):
        path = directory / ("serial.log" if not i else f"serial-{name}.log")
        try:
            build["boots"][name] = from_serial(path)
        except INVALID as error:
            print(f"airBench skipped {name}: {error}", file=sys.stderr)
    if not build["boots"]:
        return
    history = []
    for path in sorted(root.glob("2*/airbench.json"), reverse=True):
        if path.parent.name >= directory.name:
            continue
        try:
            if not (path.parent / "smoke.log").read_text().startswith("SMOKE PASS:"):
                continue
            old = json.loads(path.read_text())
            if old["target"] != build["target"] or old["host"] != build["host"]:
                continue
            if not isinstance(old["boots"], dict) or not isinstance(old["haiku"]["commit"], str):
                raise ValueError("invalid build metadata")
            for run in old["boots"].values():
                validate(run)
            history.append(old)
        except INVALID as error:
            print(f"Skipping {path}: {error}", file=sys.stderr)
    page = report(build, history)
    (directory / "airbench.json").write_text(json.dumps(build, indent=2) + "\n")
    (directory / "airbench.html").write_text(page)
    print(f"airBench: {len(build['boots'])} boot(s) recorded")


def compare(reference, candidate, output):
    def read(path):
        run = validate(json.loads(path.read_text()))
        return {"file": path.name, "target": "Saved runs", "boots": {"Local run": run}}

    first, second = read(reference), read(candidate)
    if configuration(first["boots"]["Local run"]) != configuration(second["boots"]["Local run"]):
        raise ValueError("machine, profile or workloads differ")
    if output.resolve() in (reference.resolve(), candidate.resolve()):
        raise ValueError("choose a separate HTML output")
    output.write_text(report(second, [first]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    guest = commands.add_parser("collect")
    guest.add_argument("directory", type=Path)
    guest.add_argument("root", type=Path)
    guest.add_argument("boots", nargs="+")
    local = commands.add_parser("compare")
    local.add_argument("reference", type=Path)
    local.add_argument("candidate", type=Path)
    local.add_argument("-o", "--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.action == "collect":
            collect(args.directory, args.root, args.boots)
        else:
            compare(args.reference, args.candidate, args.output)
    except INVALID as error:
        parser.error(str(error))
