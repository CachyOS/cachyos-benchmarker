#!/usr/bin/env bash
# Kernel AutoFDO training workload. See README.md for perf record examples.
# Keep recording after a failed stage, then report all failures together.
set -uo pipefail

SCRIPT_DIR=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
WORKDIR="${HOME}/profiling"
DEFAULT_KBRANCH=6.15/base
KBRANCH="${KBRANCH:-${DEFAULT_KBRANCH}}"
KTREE="${WORKDIR}/linux"
if [[ ${KBRANCH} != "${DEFAULT_KBRANCH}" ]]; then
	KTREE="${WORKDIR}/linux-${KBRANCH//\//-}"
fi
NGX_PORT=18080
NGX_UP_PORT=18082
NGX_PID=
CLIENTS=()
FAILED=()

stage() {
	local name=$1
	shift
	echo "==> ${name} ($(date +%T))"
	"$@" || { echo "!! ${name} failed (rc=$?)" >&2; FAILED+=("${name}"); }
}

# Answer the cache and run name prompts before starting the benchmarks.
benchmarker() {
	printf 'n\nautofdo\n' | "${BENCHMARKER}" "${WORKDIR}"
}

kernel_build() {
	if [[ ! -d ${KTREE}/.git ]]; then
		git clone --depth=1 -b "${KBRANCH}" https://github.com/CachyOS/linux.git "${KTREE}" || return
	fi

	# Check the repository, branch and tracked files before running mrproper.
	local origin
	origin=$(git -C "${KTREE}" remote get-url origin) || return
	origin=${origin%.git}
	if [[ ${origin} != https://github.com/CachyOS/linux && ${origin} != git@github.com:CachyOS/linux ]] ||
	   [[ $(git -C "${KTREE}" branch --show-current) != "${KBRANCH}" ]] ||
	   ! git -C "${KTREE}" diff --quiet HEAD --; then
		echo "Expected a clean CachyOS/linux ${KBRANCH} checkout in ${KTREE}" >&2
		return 1
	fi
	make -C "${KTREE}" -s mrproper &&
	make -C "${KTREE}" -s defconfig &&
	make -C "${KTREE}" -s -j"$(nproc)"
}

fs_scan() {
	# Try a cold read followed by a warm pass, without prompting during recording.
	[[ -d ${KTREE}/.git ]] || return 1
	sync
	if (( EUID == 0 )); then
		echo 3 > /proc/sys/vm/drop_caches
	else
		sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null ||
			echo "   Could not drop page cache, continuing with warm caches."
	fi
	rg -c sched "${KTREE}" > /dev/null || return
	rg -c KERNEL "${KTREE}" > /dev/null || return
	# Permission errors are expected when walking the root filesystem.
	find / -xdev -type f -name '*.conf' > /dev/null 2>&1 || true
}

block_io() {
	# Bypass the page cache for random I/O. Keep CoW metadata work short.
	local common=(--filename="${RUNDIR}/fio.dat" --size=4G --group_reporting)
	fio --name=seqwrite "${common[@]}" --rw=write --bs=1M --direct=0 --end_fsync=1 \
	    --buffer_compress_percentage=50 --refill_buffers &&
	fio --name=randread-uring "${common[@]}" --rw=randread --bs=4k --direct=1 \
	    --ioengine=io_uring --iodepth=32 --numjobs=4 --runtime=20 --time_based &&
	fio --name=randwrite-aio "${common[@]}" --rw=randwrite --bs=4k --direct=1 \
	    --ioengine=libaio --iodepth=32 --numjobs=2 --runtime=10 --time_based &&
	fio --name=randrw-buffered "${common[@]}" --rw=randrw --bs=16k --direct=0 \
	    --ioengine=psync --numjobs=4 --runtime=10 --time_based
	local rc=$?
	rm -f "${RUNDIR}/fio.dat"
	return "${rc}"
}

# These kernel-heavy stages collect samples much faster than the benchmarker.
net_stress() {
	stress-ng --sock 2 --udp 2 --sendfile 1 --splice 1 --timeout 10s --metrics-brief
}

ipc_stress() {
	stress-ng --futex 2 --epoll 1 --eventfd 2 --pipe 2 --switch 2 --poll 1 \
	          --timerfd 1 --timeout 10s --metrics-brief
}

mm_stress() {
	stress-ng --mmap 2 --fault 2 --vm 2 --vm-bytes 1G --timeout 10s --metrics-brief
}

stop_nginx() {
	local pid
	for pid in "${CLIENTS[@]}"; do
		kill -TERM "${pid}" 2>/dev/null
		wait "${pid}" 2>/dev/null
	done
	CLIENTS=()
	if [[ -n ${NGX_PID} ]]; then
		kill -QUIT "${NGX_PID}" 2>/dev/null
		wait "${NGX_PID}" 2>/dev/null
		NGX_PID=
	fi
}

cleanup() {
	stop_nginx
	rm -rf -- "${RUNDIR}"
}

nginx_load() {
	local www="${RUNDIR}/www"
	mkdir -p "${www}" || return
	echo '<html><body>hello from the kernel profile</body></html>' > "${www}/index.html" || return
	head -c 1M /dev/urandom > "${www}/big.bin" || return
	head -c 64K /dev/urandom > "${www}/64k.bin" || return
	cat > "${RUNDIR}/nginx.conf" <<EOF || return
worker_processes 4;
daemon off;
pid nginx.pid;
error_log stderr;
events { worker_connections 4096; }
http {
    access_log off;
    client_body_temp_path cb;
    proxy_temp_path px;
    fastcgi_temp_path fc;
    scgi_temp_path sc;
    uwsgi_temp_path uw;
    sendfile on;
    tcp_nopush on;
    keepalive_requests 1000000;
    keepalive_timeout 60;
    root www;
    upstream backend {
        server 127.0.0.1:${NGX_UP_PORT};
        keepalive 64;
    }
    server { listen 127.0.0.1:${NGX_UP_PORT}; }
    server {
        listen 127.0.0.1:${NGX_PORT} reuseport backlog=4096;
        location /proxy/ {
            proxy_http_version 1.1;
            proxy_set_header Connection "";
            proxy_pass http://backend/;
        }
    }
}
EOF
	nginx -e stderr -p "${RUNDIR}/" -c nginx.conf &
	NGX_PID=$!
	local i
	for ((i = 0; i < 50; i++)); do
		kill -0 "${NGX_PID}" 2>/dev/null || break
		[[ -s ${RUNDIR}/nginx.pid ]] &&
			curl --noproxy '*' -fs --max-time 1 -o /dev/null "http://127.0.0.1:${NGX_PORT}/proxy/index.html" && break
		sleep 0.1
	done
	if (( i == 50 )) || ! kill -0 "${NGX_PID}" 2>/dev/null; then
		echo "nginx loopback failed to start" >&2
		stop_nginx
		return 1
	fi

	# Two clients per mix exercise proxying, sendfile and connection churn.
	local mix pid rc=0
	local -a args
	for mix in "/index.html 64" "/proxy/index.html 64" "/big.bin 16" "/64k.bin 32" "/index.html 32 close"; do
		read -r -a args <<< "${mix}"
		for ((i = 0; i < 2; i++)); do
			timeout --preserve-status -s INT -k 1s 3s "${RUNDIR}/hload" "${NGX_PORT}" "${args[@]}" &
			CLIENTS+=("$!")
		done
		for pid in "${CLIENTS[@]}"; do
			wait "${pid}" || rc=1
		done
		CLIENTS=()
	done
	stop_nginx
	return "${rc}"
}

if (( $# )) && [[ $# != 1 || $1 != --nginx-only ]]; then
	echo "Usage: $0 [--nginx-only]" >&2
	exit 2
fi

# Check dependencies before a long recording. A supplemental run only needs nginx and its client.
required=(nginx curl cc timeout)
if (( $# == 0 )); then
	BENCHMARKER=cachyos-benchmarker
	command -v "${BENCHMARKER}" >/dev/null || BENCHMARKER="${SCRIPT_DIR}/cachyos-benchmarker"
	required+=("${BENCHMARKER}" git make rg fio stress-ng)
fi
for cmd in "${required[@]}"; do
	command -v "${cmd}" >/dev/null || { echo "Missing command: ${cmd}" >&2; exit 1; }
done

mkdir -p "${WORKDIR}" || exit 1
cd "${WORKDIR}" || exit 1
RUNDIR=$(mktemp -d "${WORKDIR}/autofdo.XXXXXXXX") || exit 1
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
cc -O2 -o "${RUNDIR}/hload" "${SCRIPT_DIR}/hload.c" || exit 1

if [[ ${1:-} == --nginx-only ]]; then
	nginx_load
	exit $?
fi

stage "cachyos-benchmarker" benchmarker
stage "kernel build"        kernel_build
stage "fs scan"             fs_scan
stage "block I/O"           block_io
stage "network"             net_stress
stage "nginx loopback"      nginx_load
stage "ipc/futex/epoll"     ipc_stress
stage "mm"                  mm_stress

if (( ${#FAILED[@]} )); then
	printf 'Failed stages: %s\n' "${FAILED[*]}" >&2
	exit 1
fi
echo "All stages completed."
