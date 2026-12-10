#!/usr/bin/env python3
"""Run a CI fixture command with a process-group deadline and durable output."""
import argparse
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--seconds', type=float, required=True)
    parser.add_argument('--log', required=True)
    parser.add_argument('--keep-success-descendants', action='store_true',
                        help='Keep services started by a successful simulator boot; deadlines still kill the group')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if args.seconds <= 0 or not command:
        parser.error('positive deadline and command required')
    path = Path(args.log)
    path.parent.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    with path.open('w', buffering=1) as log:
        log.write('START ' + repr(command) + '\n')
        print('START ' + repr(command), flush=True)
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        result = 1
        try:
            result = process.wait(timeout=args.seconds)
        except subprocess.TimeoutExpired:
            log.write('DEADLINE exceeded, terminating complete process group\n')
            result = 124
        finally:
            # Simulator boot deliberately starts services that must outlive simctl.
            if result != 0 or not args.keep_success_descendants:
                # Also reap subprocesses left by a successful parent.
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                except PermissionError as error:
                    # Simulator services can leave protected descendants in this group.
                    # Preserve the command failure/timeout, record cleanup refusal.
                    log.write("Process-group cleanup denied: " + str(error) + "\n")
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    pass
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                except PermissionError as error:
                    # Simulator services can leave protected descendants in this group.
                    # Preserve the command failure/timeout, record cleanup refusal.
                    log.write("Process-group cleanup denied: " + str(error) + "\n")
                process.wait(timeout=2)
            log.write('END status=%d elapsed=%.3f\n' % (result, time.monotonic()-started))
    print(path.read_text(), end='')
    return result if result >= 0 else 1


if __name__ == '__main__':
    sys.exit(main())
