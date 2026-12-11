#!/bin/bash
# Interleaved A/B: BASE (pristine checkout) vs PATCHED (patched checkout),
# alternating within one window. 5 pairs. Prints per-run ratios and medians.
BASE_LIB=~/src/leptris/wt/moxml-sota04-base/lib
PATCHED_LIB=~/src/leptris/wt/moxml-sota04/lib
cd ~/src/leptris/wt/460-harness || exit 1

base_ratios=()
patched_ratios=()
for i in 1 2 3 4 5; do
  b=$(ruby -I "$BASE_LIB" build_bench.rb | awk '/ratio/ {print $NF}' | tr -d x)
  p=$(ruby -I "$PATCHED_LIB" build_bench.rb | awk '/ratio/ {print $NF}' | tr -d x)
  echo "pair $i: base=$b patched=$p"
  base_ratios+=("$b")
  patched_ratios+=("$p")
done
med() { printf '%s\n' "$@" | sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }
echo "BASE median:    $(med "${base_ratios[@]}")x"
echo "PATCHED median: $(med "${patched_ratios[@]}")x"
