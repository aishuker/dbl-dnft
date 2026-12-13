"""Puts the three benchmark files of the design comparison (contracts/bench/*.csv) side by side.

    cd contracts && FOUNDRY_PROFILE=variants forge test --isolate
    cd ../analysis && python -m replay.variants
"""
import csv
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BENCH, OUT = ROOT / "contracts" / "bench", ROOT / "analysis" / "results" / "variants_comparison.csv"


def main():
    variants, table = [], {}
    for path in sorted(BENCH.glob("*.csv")):
        for row in csv.DictReader(path.open()):
            if row["variant"] not in variants:
                variants.append(row["variant"])
            cell = table.setdefault((row["metric"], int(row["n"])), {})
            cell[row["variant"]] = (row["transactions"], row["value"])
    with OUT.open("w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["metric", "components"] + [f"{v}_{what}" for v in variants for what in ("transactions", "value")])
        for (metric, n), cell in table.items():
            w.writerow([metric, n] + [x for v in variants for x in cell.get(v, ("", ""))])
    print("saved", OUT.relative_to(ROOT), "|", len(table), "rows |", ", ".join(variants))


if __name__ == "__main__":
    main()
