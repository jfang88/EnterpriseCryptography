"""Run the same check from a command line and write the Excel file (no Azure needed).

  python -m p256check --domain example.com -o results.xlsx
  python -m p256check --domains-file domains.txt -o results.xlsx
  python -m p256check www.example.com portal.example.com:8443 -o results.xlsx
  python -m p256check --domain example.com --csv results.csv
"""
from __future__ import annotations

import argparse
import sys

from .checker import Checker, Config
from .report import build_csv, build_workbook


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m p256check", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("hosts", nargs="*", help="host[:port] to check")
    ap.add_argument("-d", "--domain", action="append", default=[], help="domain to search in the CT logs")
    ap.add_argument("-f", "--domains-file", help="file with one domain per line (# comments allowed)")
    ap.add_argument("-o", "--out", help="Excel file to write (.xlsx)")
    ap.add_argument("--csv", help="CSV file to write (same columns as check-p256-chain.sh)")
    ap.add_argument("--allow-private", action="store_true",
                    help="also connect to private/internal addresses (run inside your network)")
    a = ap.parse_args(argv)

    domains = list(a.domain)
    if a.domains_file:
        with open(a.domains_file, encoding="utf-8") as f:
            for line in f:
                line = line.split("#")[0].strip()
                if line:
                    domains.append(line)
    if not domains and not a.hosts:
        ap.print_usage(sys.stderr)
        return 2
    cfg = Config.from_env()
    if a.allow_private:
        cfg.allow_private = True
    say = lambda s: print(s, file=sys.stderr)  # noqa: E731
    result = Checker(cfg).run(domains, a.hosts, progress=say,
                              on_progress=lambda d, t: print(f"\r  {d}/{t}", end="", file=sys.stderr))
    print(file=sys.stderr)
    if a.out:
        with open(a.out, "wb") as f:
            f.write(build_workbook(result))
        say(f"Wrote {a.out}")
    if a.csv:
        with open(a.csv, "w", encoding="utf-8", newline="") as f:
            f.write(build_csv(result))
        say(f"Wrote {a.csv}")
    if not a.out and not a.csv:
        sys.stdout.write(build_csv(result))
    for s, n in result.counts().items():
        say(f"  {s:<14} {n}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
