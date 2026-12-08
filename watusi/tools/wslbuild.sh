#!/bin/bash
# Windows (Git Bash): runs watusi/tools/build.sh inside WSL.  usage: watusi/tools/wslbuild.sh [test]
# The WSL distribution is "Ubuntu" unless RGN_WSL_DISTRO says otherwise.
HERE="$(cd "$(dirname "$0")/../.." && pwd)"
WP="/mnt$(cygpath -u "$HERE")"
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
wsl.exe -d "${RGN_WSL_DISTRO:-Ubuntu}" -- bash "$WP/watusi/tools/build.sh" "$WP" "${1:-release}" 2>&1 | tr -d '\0'
