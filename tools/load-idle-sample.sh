#!/bin/sh
# 空载采样：每 10 秒记一次 /proc/loadavg，持续 N 分钟。
#
#   sh load-idle-sample.sh 5      # 5 分钟
#   sh load-idle-sample.sh 30
#
# 结果写 /tmp/load-<分钟>.csv，格式：epoch 1m 5m 15m runnable/total lastpid
# 采样期间不要碰这台机器，否则测的就是你自己。

MIN="${1:-5}"
OUT="/tmp/load-${MIN}.csv"

end=$(( $(date +%s) + MIN * 60 ))
: > "$OUT"

while [ "$(date +%s)" -lt "$end" ]; do
	printf '%s %s\n' "$(date +%s)" "$(cat /proc/loadavg)" >> "$OUT"
	sleep 10
done

echo "samples=$(wc -l < "$OUT")"
awk '{
	l1 = $2; l5 = $3; l15 = $4
	if (NR == 1 || l1 < m1) m1 = l1
	if (NR == 1 || l1 > M1) M1 = l1
	if (NR == 1 || l5 < m5) m5 = l5
	if (NR == 1 || l5 > M5) M5 = l5
	if (NR == 1 || l15 < m15) m15 = l15
	if (NR == 1 || l15 > M15) M15 = l15
	s1 += l1; s5 += l5; s15 += l15
}
END {
	printf "1m  min=%.2f avg=%.3f max=%.2f\n", m1, s1/NR, M1
	printf "5m  min=%.2f avg=%.3f max=%.2f\n", m5, s5/NR, M5
	printf "15m min=%.2f avg=%.3f max=%.2f\n", m15, s15/NR, M15
}' "$OUT"
