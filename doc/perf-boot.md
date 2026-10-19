# Profiling the whole boot with `perf`

Clearfog images can run a system-wide `perf record` which starts *before* systemd, so that everything from PID 1 onwards is covered.
This is meant for debugging stuff like services which keep timing out and restarting, and which affect each other in the process.

## Recording

```sh
touch /cfg/perf-boot
reboot
```

The trigger file is one-shot: it is renamed to `/cfg/perf-boot.used` early during the next boot, so a broken setup cannot keep the box in a loop.
The recording runs for a fixed time counted from kernel start (5 minutes by default).
It cannot really run until the boot "has finished", because when services keep restarting, the boot "finishing" and services not starving each other could be very different times.
Check the progress via `systemctl status czechlight-perf-boot`, and stop early via `systemctl stop czechlight-perf-boot`.
Once done, the data is in `/run/perf-boot/perf.data`, which lives in RAM, so copy it away before rebooting.

The trigger file is sourced as a shell script, so it can override the defaults from [`start.sh`](../package/czechlight-perf-boot/start.sh):

```sh
PERF_BOOT_DURATION=600                  # seconds since kernel start
PERF_BOOT_MAX_SIZE=200M                 # perf stops writing when it gets this big
PERF_BOOT_TMPFS_SIZE=256M               # RAM which can be used for the recording
PERF_BOOT_OFFCPU_COMMS="sysrepo-ietf-al veliad-health sysrepo-plugind netopeer2-serve"
PERF_BOOT_CYCLES_FREQ=49                # CPU profiling frequency, in Hz
PERF_BOOT_DWARF_STACK=4096              # bytes of user stack copied for each sample
PERF_BOOT_EXTRA_ARGS="-z"               # extra `perf record` options, but not -F or -c
PERF_BOOT_EVENTS="-e cpu-clock -g"      # replace the default set of events altogether
PERF_BOOT_KEEP=1                        # also record the next boot
```

If perf fails to start, the boot continues without it, and the error is in `/.ov/perf-boot/perf.log` and on the console.

## What gets recorded

- CPU profile (`cycles`) with DWARF-unwound user stacks
- every context switch and wakeup, with kernel stacks
- full user stacks for context switches of selected processes (`PERF_BOOT_OFFCPU_COMMS`), i.e., where exactly they are blocked
- every signal being sent and delivered, with stacks: this shows systemd killing services on timeouts, and where the crashes happen
- block I/O requests
- the cgroup of each sample, i.e., the systemd unit
- timestamps use `CLOCK_MONOTONIC`, so they match `journalctl -o short-monotonic` and `systemd-analyze`

## Analysis

These work directly on the device:

```sh
cd /run/perf-boot

# Which events got recorded, and how many of them
perf evlist
perf report --stats

# CPU usage per systemd unit, then per process; look at the `cycles` section
perf report --stdio --sort cgroup,comm

# Timeline of all scheduling, including how long each task waited for the CPU and how long it slept
perf sched timehist -w
perf sched timehist -p <PID>
perf sched latency

# Where are the selected processes blocked? Look for the sched_switch entries with userspace frames,
# there's a dedicated copy of that event which has full user stacks for PERF_BOOT_OFFCPU_COMMS.
perf script --comms sysrepo-ietf-al -F comm,tid,time,event,trace,ip,sym,dso | less

# Who killed whom, and when. Signal 15 is SIGTERM, 9 is SIGKILL, 6 is SIGABRT, 11 is SIGSEGV.
perf script -F comm,pid,time,event,trace,ip,sym,dso | grep -A25 ' signal:signal_'

# Process lifecycle: every fork, exec and exit
perf script --show-task-events -F comm,pid,time,event | grep -E 'PERF_RECORD_(COMM|FORK|EXIT)'
```

Compare the timestamps with `journalctl -b -o short-monotonic` to see what systemd thought was happening at that time.

For flame graphs or for analysis on a workstation, `perf script > out.txt` on the device produces a text file with all symbols resolved.
Alternatively, copy `perf.data` and use `perf report --symfs=output/target --vmlinux=output/build/linux-*/vmlinux` from the matching Buildroot build.
