#!/usr/bin/env python3
"""Read independent outcome logs from Paws and a paired reference agent."""
import argparse
import json
import statistics
from pathlib import Path


def read_results(path):
    results = {}
    for line in Path(path).read_text().splitlines():
        if line.startswith("BENCHMARK_RESULT "):
            result = json.loads(line.removeprefix("BENCHMARK_RESULT "))
        elif line.startswith("{"):
            result = json.loads(line)
        else:
            continue
        if result["id"] in results:
            raise ValueError(f"Duplicate task id: {result['id']}")
        results[result["id"]] = result
    return results


def summary(results):
    passed = [x for x in results.values() if x["passed"]]
    first_actions = [x["firstActionSeconds"] for x in results.values() if x.get("firstActionSeconds") is not None]
    interrupted = [x for x in results.values() if x.get("status", "").startswith("Paused")]
    return {"attempted": len(results), "passed": len(passed),
            "interrupted": len(interrupted),
            "passed_checks": sum(x.get("passedChecks", 0) for x in results.values()),
            "total_checks": sum(x.get("totalChecks", 0) for x in results.values()),
            "median_first_action_seconds": statistics.median(first_actions) if first_actions else None,
            "median_success_seconds": statistics.median(x["elapsedSeconds"] for x in passed) if passed else None}


parser = argparse.ArgumentParser()
parser.add_argument("paws")
parser.add_argument("--reference")
args = parser.parse_args()
paws = read_results(args.paws)
report = {"paws": summary(paws), "paired_coverage": None}
if args.reference:
    reference = read_results(args.reference)
    common = paws.keys() & reference.keys()
    successful_reference = [task for task in common if reference[task]["passed"]]
    both = sum(paws[task]["passed"] for task in successful_reference)
    report.update(reference=summary(reference), paired_tasks=len(common), reference_successful=len(successful_reference),
                  both_passed=both, paired_coverage=both / len(successful_reference) if successful_reference else None,
                  unpaired_paws=sorted(paws.keys() - reference.keys()), unpaired_reference=sorted(reference.keys() - paws.keys()))
print(json.dumps(report, indent=2))
