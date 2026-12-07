#!/usr/bin/env bash
# GitHub's pinned Ubuntu 22.04 release runners only. Run as a separate
# preflight to diagnose distro package failures without rebuilding SDKs.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt_get() {
  sudo apt-get -o DPkg::Lock::Timeout=180 -o Acquire::Retries=3 "$@"
}
# The Jammy hosted images preinstall LLVM's versioned libunwind development
# headers. GStreamer requires the distribution's libunwind-dev, which
# conflicts with those headers. Resolve the development-package replacement
# in one transaction; do not explicitly remove runtime libraries.
mapfile -t unwind_conflicts < <(
  dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' 'libunwind-[0-9]*-dev' 2>/dev/null |
    awk '$2 == "installed" { print $1 "-" }' || true
)
printf 'Conflicting installed development packages: %s\n' "${unwind_conflicts[*]:-(none)}"
for attempt in 1 2 3; do
  if apt_get update && apt_get install -y \
    clang cmake ninja-build pkg-config \
    libgtk-3-dev liblzma-dev libstdc++-12-dev libsecret-1-dev \
    libayatana-appindicator3-dev libgstreamer1.0-dev \
    libgstreamer-plugins-base1.0-dev libunwind-dev "${unwind_conflicts[@]}"; then
    pkg-config --exists gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0
    exit 0
  fi
  echo "apt attempt $attempt failed; retrying" >&2
  sleep $((attempt * 15))
done
apt-cache policy libunwind-dev libunwind8 libgstreamer1.0-dev || true
echo "apt failed three times" >&2
exit 1
