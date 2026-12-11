"""Live status of a training run (newest run if no name given).

    python/.venv/bin/python python/status.py [<name>]
"""
import json
import sys
import time

import psutil

from mtrl import ROOT, footprint_mb, format_status


def main():
    runs = sorted((ROOT / "runs").glob("*/status.json"), key=lambda p: p.stat().st_mtime)
    path = ROOT / "runs" / sys.argv[1] / "status.json" if len(sys.argv) > 1 else (runs[-1] if runs else None)
    if not path or not path.exists():
        sys.exit("no status yet (it is written a minute after training starts)")
    st = json.loads(path.read_text())
    ram = None
    if st["state"] == "running" and psutil.pid_exists(st["pid"]):
        me = psutil.Process(st["pid"])
        ram = sum(footprint_mb(p.pid) for p in [me] + me.children(recursive=True))
    elif st["state"] == "running":
        st["state"] = "not running (crashed or killed?)"
    print(format_status(st, ram))
    if ram is None:
        print(f"disk         {st['disk_mb']:.0f} MB")
    print(f"Mac free RAM {psutil.virtual_memory().available / 2**20:.0f} MB   "
          f"(status is {time.time() - st['updated']:.0f} s old)")


if __name__ == "__main__":
    main()
