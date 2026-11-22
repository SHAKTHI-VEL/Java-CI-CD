#!/bin/sh
# Gate on JMeter results. Usage: jmeter-check.sh results.jtl <max_error_pct> <max_p95_ms> [label]
# Works with busybox (the JMeter image is Alpine), so no python/jq needed. Exit 1 on breach.
set -eu
jtl="$1"; max_err="$2"; max_p95="$3"; label="${4:-compute}"

# CSV columns (JMeter default): 1 timeStamp, 2 elapsed, 3 label, 4 responseCode, 8 success
total=$(awk -F, 'NR>1' "$jtl" | wc -l)
errors=$(awk -F, 'NR>1 && $8!="true"' "$jtl" | wc -l)
[ "$total" -gt 0 ] || { echo "FAIL: no samples recorded"; exit 1; }

p95=$(awk -F, -v l="$label" 'NR>1 && $3==l {print $2}' "$jtl" | sort -n | awk '{a[NR]=$1} END{ if(NR==0){print -1} else {i=int(NR*0.95); if(i<1)i=1; print a[i]} }')
[ "$p95" -ge 0 ] || { echo "FAIL: no samples for label '$label'"; exit 1; }

err_pct=$(awk -v e="$errors" -v t="$total" 'BEGIN{printf "%.2f", e*100/t}')
echo "samples=$total errors=$errors (${err_pct}%, limit ${max_err}%)  p95(${label})=${p95}ms (limit ${max_p95}ms)"

fail=0
awk -v v="$err_pct" -v m="$max_err" 'BEGIN{exit !(v>m)}' && { echo "FAIL: error rate above limit"; fail=1; }
[ "$p95" -gt "$max_p95" ] && { echo "FAIL: p95 above limit"; fail=1; }
[ "$fail" -eq 0 ] && echo "PASS: within thresholds"
exit "$fail"
