#!/bin/bash
# Fills the memory up to a share of the total for a while, to see the card under
# load. The bar turns orange from 70% and red from 85%.
# Usage: stress_ram.sh [percent] [seconds]
percent=${1:-80}
seconds=${2:-60}

# Any higher and the kernel could start killing programs.
if ! ((percent >= 1 && percent <= 90)); then
  echo "The percent must be between 1 and 90" >&2
  exit 1
fi

# What is missing to get there, in KiB. Counts used memory like src/memory.zig.
missing=$(awk -v percent="$percent" '
  { kib[$1] = $2 }
  END {
    cache = kib["Buffers:"] + kib["Cached:"] + kib["SReclaimable:"] - kib["Shmem:"]
    used = kib["MemTotal:"] - kib["MemFree:"] - cache
    printf "%d", kib["MemTotal:"] * percent / 100 - used
  }' /proc/meminfo)
if ((missing <= 0)); then
  echo "The memory is already at $percent% or more" >&2
  exit 1
fi

trap 'kill $(jobs -p) 2>/dev/null' EXIT
trap 'exit 130' INT TERM
# tail keeps its whole input in memory while it waits for the end of the line.
timeout "$seconds" bash -c '{ head -c "$1K" /dev/zero; sleep infinity; } | tail' _ "$missing" >/dev/null &
echo "Adding $((missing / 1024)) MiB to reach $percent% for $seconds s. Ctrl+C to stop."
wait
