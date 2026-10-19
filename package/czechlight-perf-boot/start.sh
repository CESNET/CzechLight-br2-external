#!/bin/sh

# Launched from init-czechlight.sh before systemd starts, so that the recording covers the whole boot.
# Whatever happens here, the boot must proceed, so nothing is fatal.

CONF=/cfg/perf-boot
OUT=/.ov/perf-boot

# How long to record, counted from kernel start. This is *not* tied to "boot has finished" because when services
# keep restarting, the interesting stuff happens long after systemd considers the boot done.
PERF_BOOT_DURATION=300
PERF_BOOT_MAX_SIZE=200M
PERF_BOOT_TMPFS_SIZE=256M
# Off-CPU stack traces (where are these threads blocked, and for how long?) are expensive, so they're only
# recorded for these comm names. Note that the kernel truncates them to 15 characters.
PERF_BOOT_OFFCPU_COMMS="sysrepo-ietf-al veliad-health sysrepo-plugind netopeer2-serve"
PERF_BOOT_CYCLES_FREQ=49
PERF_BOOT_DWARF_STACK=4096
# Extra arguments for `perf record`; do not use -F or -c here, see below
PERF_BOOT_EXTRA_ARGS=
# Replace the event selection altogether
PERF_BOOT_EVENTS=
# Keep the trigger file so that the next boot is recorded as well
PERF_BOOT_KEEP=0

# One-shot, so that a broken setup cannot be stuck in a reboot loop.
if ! mv ${CONF} ${CONF}.used; then
  echo "perf-boot: cannot disarm ${CONF}, not recording"
  exit 0
fi
sync
. ${CONF}.used
if [ "${PERF_BOOT_KEEP}" = 1 ]; then
  cp ${CONF}.used ${CONF}
fi

echo "perf-boot: starting the recording"

# perf needs these; systemd will happily reuse them instead of mounting its own
/bin/mount -t proc proc /proc -o rw,nosuid,nodev,noexec,relatime
/bin/mount -t sysfs sysfs /sys -o rw,nosuid,nodev,noexec,relatime
/bin/mount -t tracefs tracefs /sys/kernel/tracing -o rw,nosuid,nodev,noexec,relatime

# Do not eat up all RAM, an OOM would change what we're trying to observe
/bin/mkdir -p ${OUT}
/bin/mount -t tmpfs tmpfs ${OUT} -o mode=0700,size=${PERF_BOOT_TMPFS_SIZE}

if [ -z "${PERF_BOOT_EVENTS}" ]; then
  OFFCPU_FILTER=
  for COMM in ${PERF_BOOT_OFFCPU_COMMS}; do
    OFFCPU_FILTER="${OFFCPU_FILTER:+${OFFCPU_FILTER} || }prev_comm == \"${COMM}\""
  done
  DWARF="call-graph=dwarf,stack-size=${PERF_BOOT_DWARF_STACK}"
  # No global -F or -c, that would turn the tracepoints into sampled events as well.
  # - cycles: what's burning the CPU
  # - sched_switch, sched_wakeup*: who's blocked on whom, for `perf sched timehist` and `perf sched latency`.
  #   That one only gets kernel stacks, ARM's frame pointers are useless for userspace.
  # - the second sched_switch: full user stacks of the blocked threads, but only for the selected processes.
  #   It has to come second because `perf sched` only looks at the first event of a given name.
  # - signals: who sends SIGTERM/SIGKILL on timeouts (systemd's stack), where do SIGSEGV/SIGABRT happen
  # - block I/O: is that eMMC slow?
  set -- \
    -e "cycles/freq=${PERF_BOOT_CYCLES_FREQ},${DWARF}/" \
    -e "sched:sched_switch/call-graph=fp/"
  if [ -n "${OFFCPU_FILTER}" ]; then
    set -- "$@" -e "sched:sched_switch/${DWARF}/" --filter "${OFFCPU_FILTER}"
  fi
  set -- "$@" \
    -e "sched:sched_wakeup/call-graph=fp/" \
    -e "sched:sched_wakeup_new/call-graph=fp/" \
    -e "signal:signal_generate/${DWARF}/" \
    -e "signal:signal_deliver/${DWARF}/" \
    -e "block:block_rq_issue/call-graph=fp/" \
    -e "block:block_rq_complete/call-graph=no/"
else
  set -- ${PERF_BOOT_EVENTS}
fi

# Make sure that the events are live before systemd starts: perf starts disabled, and it only ACKs our "enable"
# once its main loop runs.
/bin/mkfifo ${OUT}/ctl ${OUT}/ack
exec 3<>${OUT}/ctl 4<>${OUT}/ack

/usr/bin/perf record \
  --all-cpus \
  --all-cgroups \
  --clockid=monotonic \
  --buildid-mmap \
  --mmap-pages=1024 \
  --max-size=${PERF_BOOT_MAX_SIZE} \
  --control=fd:3,4 \
  --delay=-1 \
  --output=${OUT}/perf.data \
  "$@" \
  ${PERF_BOOT_EXTRA_ARGS} \
  </dev/null >${OUT}/perf.log 2>&1 &
PERF_PID=$!

echo enable >&3
STARTED=0
for _ in $(seq 60); do
  if read -r -t 1 ACK <&4 && [ "${ACK}" = ack ]; then
    STARTED=1
    break
  fi
  kill -0 ${PERF_PID} 2>/dev/null || break
done
exec 3>&- 4>&-

if [ ${STARTED} = 1 ]; then
  echo ${PERF_PID} > ${OUT}/perf.pid
  echo ${PERF_BOOT_DURATION} > ${OUT}/duration
  echo "perf-boot: recording for ${PERF_BOOT_DURATION}s since boot into ${OUT}/perf.data"
else
  kill -KILL ${PERF_PID} 2>/dev/null
  echo "perf-boot: perf failed to start, see ${OUT}/perf.log"
  cat ${OUT}/perf.log
fi
