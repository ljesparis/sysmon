#!/bin/bash
# Keeps some CPUs busy for a while, to see the card under load.
# Usage: stress_cpu.sh [CPUs] [seconds]
cpus=${1:-5}
seconds=${2:-90}

trap 'kill $(jobs -p) 2>/dev/null' EXIT
trap 'exit 130' INT TERM
for ((i = 0; i < cpus; i++)); do
  timeout "$seconds" yes >/dev/null &
done
echo "Using $cpus CPUs for $seconds s. Ctrl+C to stop."
wait
