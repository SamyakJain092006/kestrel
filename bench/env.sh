#!/usr/bin/env bash
# Writes bench/ENVIRONMENT.md: the machine, OS and compiler state that every
# benchmark result depends on, plus a short environment id.
# Run from the repo root:  ./bench/env.sh
set -euo pipefail

out="bench/ENVIRONMENT.md"
tmp="$(mktemp)"
trap 'rm -f "${tmp}"' EXIT

val() {
    local result
    result="$("$@" 2>/dev/null | head -n1)" || true
    echo "${result:-unavailable}"
}

file_val() {
    if [[ -r "$1" ]]; then head -n1 "$1"; else echo "unavailable"; fi
}

cpu="$(lscpu | sed -n 's/^Model name: *//p' | head -n1)"
microcode="$(grep -m1 microcode /proc/cpuinfo | sed 's/.*: *//')" || microcode="unavailable"
kernel="$(uname -r)"
governor="$(file_val /sys/devices/system/cpu/cpu2/cpufreq/scaling_governor)"
no_turbo="$(file_val /sys/devices/system/cpu/intel_pstate/no_turbo)"
smt="$(file_val /sys/devices/system/cpu/smt/active)"
power_profile="$(val powerprofilesctl get)"
paranoid="$(file_val /proc/sys/kernel/perf_event_paranoid)"
clang_version="$(val clang++ --version)"
gcc_version="$(val g++ --version)"
if [[ -r build/release/CMakeCache.txt ]]; then
    release_flags="$(sed -n 's/^CMAKE_CXX_FLAGS:STRING=//p' build/release/CMakeCache.txt)"
else
    release_flags="unavailable (configure the release preset first)"
fi

{
    echo "| Item | Value |"
    echo "|---|---|"
    echo "| CPU | ${cpu} |"
    echo "| Microcode | ${microcode} |"
    echo "| Kernel | ${kernel} |"
    echo "| Governor (CPU 2) | ${governor} |"
    echo "| Turbo disabled (no_turbo) | ${no_turbo} |"
    echo "| SMT active | ${smt} |"
    echo "| Power profile | ${power_profile} |"
    echo "| perf_event_paranoid | ${paranoid} |"
    echo "| clang | ${clang_version} |"
    echo "| gcc | ${gcc_version} |"
    echo "| Release CXX flags | ${release_flags:-none} |"
} > "${tmp}"

env_id="$(sha256sum "${tmp}" | cut -c1-8)"

commit="$(git rev-parse --short HEAD)"
if [[ -n "$(git status --porcelain)" ]]; then dirty="yes"; else dirty="no"; fi
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

{
    echo "# Benchmark environment"
    echo
    echo "Environment id: **${env_id}**"
    echo
    cat "${tmp}"
    echo "| Git commit | ${commit} |"
    echo "| Uncommitted changes | ${dirty} |"
    echo "| Generated (UTC) | ${now} |"
} > "${out}"

echo "Wrote ${out} (environment id ${env_id})"