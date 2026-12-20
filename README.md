#### This is a small script for Arch-compatible distros that runs simple benchmarks and stress tests.

Benchmarks are grouped into two categories in the generated charts:

**Category 1 — Throughput & Compilation** (all ↓ lower is better):
* perf sched & mem
* stress-ng cpu & mem
* xz compression
* ffmpeg compilation
* y-cruncher pi calculation
* argon2 hashing
* blender rendering
* primesieve
* kernel defconfig
* namd
* x265 encoding

**Category 2 — Scheduler Latency** (per-metric direction):
* schbench wakeup latency (us) — ↓ lower is better
* schbench throughput (rps) — ↑ higher is better
* cyclictest scheduling latency (us) — ↓ lower is better

## Quick Start

```bash
# Run the full benchmark suite in a working directory
sudo ./cachyos-benchmarker /path/to/workdir

# The script will:
#   1. Prompt you to drop the page cache
#   2. Ask for a run label (or press Enter for auto-generated name)
#   3. Download all required assets into the working directory
#   4. Run all 14 benchmarks (this takes 15–25 minutes)
#   5. Generate a .log file, charts, CSV, JSON, and HTML report

# After completion, the working directory contains:
#   benchie_<label>_<date>.log        — raw benchmark results
#   categorized_comparison_All.png    — stacked chart (Category 1 + 2)
#   kernel_version_comparison_All.png — cross-kernel grouped chart
#   test_performance.html             — interactive HTML report
#   test_results_*.csv / .json        — machine-readable exports

# Example: compare two different kernels by running in separate directories
sudo ./cachyos-benchmarker /tmp/bench-kernel-A
# reboot into kernel B
sudo ./cachyos-benchmarker /tmp/bench-kernel-B

# Then run the scraper against both logfiles to generate a combined comparison:
cd /tmp/bench-comparison && cp /tmp/bench-kernel-A/benchie_*.log . && cp /tmp/bench-kernel-B/benchie_*.log . && python3 /path/to/benchmark_scraper.py
```

## How It Works

*   **cachyos-benchmarker**: The core script. It prepares the environment, downloads necessary assets, and runs a suite of 14 synthetic and real-world benchmarks (such as `stress-ng`, Blender CPU render, FFmpeg/Kernel compilation, x265 encoding, schbench, and cyclictest). Results, along with detailed system and `sched-ext` information, are logged to a `.log` file.
*   **benchmark_scraper.py**: A visualization and data extraction tool. It parses the generated `.log` files to aggregate performance metrics, compare different kernel or scheduler configurations, and generate a categorized composite chart with two sections (Throughput & Compilation / Scheduler Latency), alongside a cross-kernel comparison chart and an HTML report. It also automatically exports the aggregated raw data to time-stamped `.csv` and `.json` files for further analysis.
*   **kernel-autofdo.sh** runs the unattended benchmark suite, a kernel build, filesystem scans, fio, and short network, IPC and memory workloads for kernel AutoFDO training.

## Kernel AutoFDO training

Run `kernel-autofdo.sh` as your normal user from this checkout. Keep `hload.c` beside it. The script builds this epoll client with `cc` and starts its own nginx on `127.0.0.1` ports 18080 and 18082. The loopback stage exercises static files, proxying, keep-alive and short-lived connections.

Install the benchmarker dependencies, kernel build tools, `fio`, `ripgrep`, `stress-ng`, `nginx` and `curl`. Use a disk-backed `~/profiling` with room for benchmark assets, a kernel build and a temporary 4 GiB fio file.

* The default `6.15/base` build reuses `~/profiling/linux`. Set `KBRANCH` to build another branch in a separate checkout. The script runs `make mrproper` and `make defconfig` on each run, so keep these trees dedicated to training.
* The filesystem scan tries to drop caches system-wide using `sudo -n`. If unavailable, it continues with warm caches.
* If a stage fails, the remaining stages still run. The script lists failed stages and exits with a nonzero status.

With no arguments the script runs the full sequence. Use `--stage NAME` to record one workload. The available names are `benchmarker`, `kbuild`, `fs`, `fio`, `network`, `nginx`, `ipc` and `mm`. The standalone `fs` stage fetches the source tree if needed. Only `nginx` builds the loopback client. The old `--nginx-only` option still works.

```bash
./kernel-autofdo.sh --list
./kernel-autofdo.sh --check
./kernel-autofdo.sh --stage fio --check
./kernel-autofdo.sh --stage fio
```

Append `--check` to check the selected stage commands without starting a workload. The [kernel-autofdo](https://github.com/ptr1337/kernel-autofdo) CachyOS presets use this interface to collect and weight each stage independently.

Start `perf` separately for manual recordings. Check system-wide kernel sampling and symbol access before recording. The script leaves `kernel.perf_event_paranoid` and `kernel.kptr_restrict` unchanged. This example uses AMD branch sampling with a fixed period and a libpfm-enabled `perf`.

```bash
data="$(uname -r).data"
perf record --pfm-events RETIRED_TAKEN_BRANCH_INSTRUCTIONS:k \
    -a -N -b -c 100003 -z -m 1024 -o "$data" -- ./kernel-autofdo.sh
perf report -i "$data" --stats | grep -E 'THROTTLE|LOST'
perf report -i "$data" --sort comm
```

If idle state 0 is an enabled `POLL` state, you can disable it with `sudo cpupower idle-set -d 0` before recording. Restore it with `sudo cpupower idle-set -e 0` afterwards, including after an interrupted run.

For a supplemental nginx recording, replace the end of the `perf record` command with `-o "$(uname -r)-nginx.data" -- ./kernel-autofdo.sh --nginx-only`. This skips the benchmark suite, build, filesystem scans, fio and stress-ng.

# Credits

- Torvic: Author of this script
- https://github.com/julmajustus for creating the scrapper
