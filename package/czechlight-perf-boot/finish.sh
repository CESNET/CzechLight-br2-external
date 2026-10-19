#!/bin/sh

# Stops the `perf record` which was launched by start.sh.
# With --wait, first sleep until the configured time since boot has passed.

OUT=/.ov/perf-boot

[ -f ${OUT}/perf.pid ] || exit 0
PERF_PID=$(cat ${OUT}/perf.pid)

if [ "$1" = --wait ]; then
  UPTIME=$(cut -d. -f1 /proc/uptime)
  REMAINING=$(( $(cat ${OUT}/duration) - UPTIME ))
  if [ ${REMAINING} -gt 0 ]; then
    echo "Recording for another ${REMAINING}s"
    sleep ${REMAINING}
  fi
fi

# This perf is not our child, and the PID might have been reused if it already exited (e.g., due to --max-size)
if [ "$(cat /proc/${PERF_PID}/comm 2>/dev/null)" = perf ]; then
  echo "Stopping perf"
  kill -INT ${PERF_PID}
  while [ -d /proc/${PERF_PID} ]; do
    sleep 1
  done
fi
rm -f ${OUT}/perf.pid ${OUT}/ctl ${OUT}/ack

cat ${OUT}/perf.log
echo "Recording is available in ${OUT}/perf.data, also reachable via /run/perf-boot"
