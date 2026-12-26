#!/bin/sh
# The machine as a results file records it, one line each: the CPU, its cores,
# the memory in GB, and the system with Node's names (as every language's
# results write it). Run by the Swift, OCaml and Roc benchmarks.
if [ "$(uname -s)" = Darwin ]; then
  cpu=$(sysctl -n machdep.cpu.brand_string)
  cores=$(sysctl -n hw.ncpu)
  kb=$(($(sysctl -n hw.memsize) / 1024))
else
  cpu=$(sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -n 1)
  cores=$(nproc)
  kb=$(awk '/^MemTotal/ { print $2 }' /proc/meminfo)
fi
case $(uname -m) in x86_64) arch=x64 ;; aarch64 | arm64) arch=arm64 ;; *) arch=$(uname -m) ;; esac
printf '%s\n%s\n%s\n%s %s %s\n' "${cpu:-unknown}" "$cores" "$(((kb + 524288) / 1048576))" \
  "$(uname -s | tr '[:upper:]' '[:lower:]')" "$(uname -r)" "$arch"
