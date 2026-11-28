# 从 tc -s class show 输出中提取 "classid bytes"
# 兼容 "class htb 10:100 parent 10:1 leaf 80e5: prio 1 rate ..." 形式
/^class htb/ {
	id = ""
	for (i = 1; i <= NF; i++) {
		if ($i ~ /^[0-9]+:[0-9]+$/) {
			id = $i
			sub(/^[0-9]+:/, "", id)
			break
		}
	}
	next
}
/Sent/ {
	if (id != "") {
		print id, $2
		id = ""
	}
}
