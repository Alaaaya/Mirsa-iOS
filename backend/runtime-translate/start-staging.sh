#!/bin/bash
set -eu
# Host init can run as root. Drop privileges before tmux, files, or PostgreSQL.
# Keep the existing kit-owned tmux namespace and database unchanged.
if [ "$(id -u)" -eq 0 ]; then
 exec /usr/sbin/runuser -u kit -- /bin/bash "$0" "$@"
fi
p=/home/kit/runtime-staging25
tmux -L mirsa-runtime-staging25 has-session -t staging 2>/dev/null || tmux -L mirsa-runtime-staging25 new-session -d -s staging "exec $p/run.sh >>$p/server.log 2>&1"
