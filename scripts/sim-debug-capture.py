#!/usr/bin/env python3
"""Read-only bounded process and simulator evidence, no launches or boots."""
import argparse
import os
from pathlib import Path
import selectors
import signal
import subprocess
import time

def record(command, path, seconds, maximum=262144):
    started = time.monotonic()
    reason = "complete"
    total = 0
    with Path(path).open("wb") as output:
        output.write((repr(command)+"\n").encode())
        try:
            process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        except OSError as error:
            output.write((repr(error)+"\n").encode())
            return "unavailable"
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        try:
            while True:
                remaining = seconds-(time.monotonic()-started)
                if remaining <= 0:
                    reason="deadline"
                    break
                ready=selector.select(min(remaining,0.1))
                if not ready:
                    continue
                chunk=os.read(process.stdout.fileno(),min(65536,maximum-total+1))
                if not chunk:
                    break
                allowed=chunk[:maximum-total]
                output.write(allowed)
                total+=len(allowed)
                if total >= maximum:
                    reason="output-limit"
                    break
        finally:
            selector.close()
            # EOF does not guarantee that the root child has exited yet. Reap a
            # completed command before considering group cleanup, preserving its
            # real exit status on Darwin instead of signaling an empty group.
            if reason == "complete":
                try:
                    process.wait(timeout=max(0, seconds-(time.monotonic()-started)))
                except subprocess.TimeoutExpired:
                    reason="deadline"
            cleanup="not-required"
            if reason != "complete":
                try:
                    os.killpg(process.pid,signal.SIGKILL)
                    cleanup="group-killed"
                except ProcessLookupError:
                    cleanup="group-absent"
                except PermissionError:
                    cleanup="permission-denied"
            process.stdout.close()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                reason="reap-timeout"
            output.write(("\nCAPTURE reason="+reason+" exit="+str(process.returncode)+" cleanup="+cleanup+" elapsed="+str(round(time.monotonic()-started,3))+"\n").encode())
    return reason

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("output")
    args=parser.parse_args()
    output=Path(args.output)
    output.mkdir(parents=True,exist_ok=True)
    record(["/bin/ps","-axo","pid,ppid,stat,%cpu,etime,command"],output/"processes.log",4)
    processes=(output/"processes.log").read_text(errors="replace")
    for label,term in (("fixture","/KeyboardBarTests.app/KeyboardBarTests"),("service","CoreSimulatorService"),("launch","simctl launch")):
        candidates=[line.split()[0] for line in processes.splitlines() if term in line and line.split() and line.split()[0].isdigit()]
        if candidates:
            # sample writes to stdout so storage limits apply to the actual sample.
            record(["/usr/bin/sample",candidates[0],"2","-file","/dev/stdout"],output/(label+"-sample.log"),6)
    record(["xcrun","simctl","spawn","booted","log","show","--last","3m","--style","compact","--predicate",'process == "KeyboardBarTests" OR process == "SpringBoard" OR process == "runningboardd"'],output/"simulator.log",10)
    record(["/usr/bin/log","show","--last","3m","--style","compact","--predicate",'process == "CoreSimulatorService" OR process == "simctl"'],output/"host.log",10)

if __name__ == "__main__":
    main()
