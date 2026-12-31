#!/usr/bin/env bash
# Plays the test discs with libdvdnav and saves what it read to <discs>/traces.
# TraceTests compares NativeDVDNavigator with these files.
# For other discs, pass a folder of discs and a file with one scenario per line:
#   make-traces.sh <discs> <scenarios>    then run TraceTests with DVD_DISCS=<discs>
# Requires: brew install libdvdnav pkg-config
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
discs="${1:-$here/../../sample-generator/output}"
tool="$(mktemp -d)/trace"
# shellcheck disable=SC2046
clang -O1 "$here/trace.c" -o "$tool" $(pkg-config --cflags --libs dvdnav dvdread)
mkdir -p "$discs/traces"

n=0
trace() { # trace <disc> [step ...]
  n=$((n + 1))
  local file; file="$discs/traces/$(printf '%02d' "$n").txt"
  { echo "$*"; "$tool" "$discs/$1" "${@:2}" 2>/dev/null | grep -v '^libdvd'; } > "$file"
}

if [ $# -ge 2 ]; then
  while read -r -a words; do trace "${words[@]}"; done < "$2"
  echo "Wrote $n traces to $discs/traces"
  exit
fi

for disc in "$discs"/disc_*/; do trace "$(basename "$disc")"; done
menus=disc_13_menus
trace $menus still:down still:down still:down still:right still:down still:select
trace $menus still:select nav3:menu still:up still:select      # audio choice, then resume
trace $menus still:select nav2:menu still:down still:select    # chapter 2 from the root menu
trace $menus still:down still:select still:select              # timed still loop in the audio menu
trace $menus still:down still:select still:select nav1:down nav1:select
trace $menus still:down still:select still:select nav1:up nav1:select
trace $menus still:up still:select still:select                # cell command, then back to the disc menu
trace $menus still:down still:select still:select nav1:menu  # Menu in a submenu opens the root menu
trace disc_10_multi_angle nav1:angle2
trace disc_10_multi_angle nav1:angle3
trace disc_10_multi_angle nav3:angle2 nav4:angle3 nav3:angle1
for disc in disc_02_vmg_menu_button disc_08_pre_post_commands disc_09_gprm_conditional disc_11_chapter_loop; do
  trace $disc still:select still:select
done
echo "Wrote $n traces to $discs/traces"
