#!/bin/sh
# Log black box.
#
# Subcommands:
#   run            foreground supervisor: persists the ring buffer and rotates it
#   status         one-line state summary (used by LuCI)
#   rotate         force a rotation now
#   clear          delete all stored logs
#
# Why not just `option log_file` in /etc/config/system?
#   That spawns `logread -f -F` with no size limit and no rotation. On a device
#   with a 1.7G overlay a chatty daemon fills the disk. Here the file is capped
#   and rotated, so retention is bounded by configuration rather than by luck.
#
# Why truncate instead of rename on rotate?
#   `logread -f` keeps an open fd on the file. Renaming would leave the daemon
#   writing to the now-unlinked inode and the live path would stop growing.
#   Truncating in place was verified to keep the writer working (O_APPEND).

. /lib/functions.sh

STATE_DIR="/var/run/logbox"
LOG_TAG="logbox"

log() {
	logger -p daemon.notice -t "$LOG_TAG" "$*"
}

cfg() {
	uci -q get "logbox.main.$1"
}

# ------------------------------------------------------------------ config ---

load_cfg() {
	DIR="$(cfg dir)";            [ -z "$DIR" ]        && DIR="/overlay/logbox"
	MAX_KB="$(cfg max_size)";    [ -z "$MAX_KB" ]     && MAX_KB=2048
	KEEP="$(cfg keep)";          [ -z "$KEEP" ]       && KEEP=3
	CRASH_KEEP="$(cfg crash_keep)"; [ -z "$CRASH_KEEP" ] && CRASH_KEEP=5

	case "$MAX_KB" in ''|*[!0-9]*) MAX_KB=2048 ;; esac
	case "$KEEP" in ''|*[!0-9]*) KEEP=3 ;; esac
	case "$CRASH_KEEP" in ''|*[!0-9]*) CRASH_KEEP=5 ;; esac

	[ "$MAX_KB" -lt 64 ] && MAX_KB=64
	[ "$KEEP" -lt 1 ] && KEEP=1
	[ "$CRASH_KEEP" -lt 1 ] && CRASH_KEEP=1

	LIVE="$DIR/messages"
	BOOTSTATE="$DIR/boot.state"
}

# ------------------------------------------------------------ boot markers ---

# Called at supervisor start. A marker still saying "dirty" means the previous
# boot never reached a clean shutdown, which is exactly the case this feature
# exists for: preserve that generation under a crash name before it is
# overwritten by the new boot's output.
mark_boot() {
	mkdir -p "$DIR"

	if [ -f "$BOOTSTATE" ] && [ "$(cat "$BOOTSTATE" 2>/dev/null)" = "dirty" ]; then
		local stamp
		stamp="$(date '+%Y%m%d-%H%M%S')"
		if [ -s "$LIVE" ]; then
			cp "$LIVE" "$DIR/crash-$stamp.log" 2>/dev/null
			log "previous boot did not shut down cleanly; preserved $DIR/crash-$stamp.log ($(wc -c < "$LIVE" 2>/dev/null) bytes)"
		else
			log "previous boot did not shut down cleanly (no log captured)"
		fi
		prune_crash
	fi

	echo dirty > "$BOOTSTATE"
}

mark_clean() {
	mkdir -p "$DIR"
	echo clean > "$BOOTSTATE"
}

# Keep only the newest $CRASH_KEEP crash files.
prune_crash() {
	local n=0 f
	for f in $(ls -1t "$DIR"/crash-*.log 2>/dev/null); do
		n=$((n + 1))
		[ "$n" -gt "$CRASH_KEEP" ] && rm -f "$f"
	done
}

# --------------------------------------------------------------- rotation ---

rotate() {
	local i

	# A leftover messages.old is busybox logread's own rotation from before the
	# reader limit was raised; it is not one of the generations managed here and
	# would never be pruned.
	rm -f "$LIVE.old"

	# messages.(KEEP-1) is the oldest kept generation; drop it.
	rm -f "$LIVE.$KEEP"

	i=$((KEEP - 1))
	while [ "$i" -ge 1 ]; do
		[ -f "$LIVE.$i" ] && mv -f "$LIVE.$i" "$LIVE.$((i + 1))"
		i=$((i - 1))
	done

	if [ -s "$LIVE" ]; then
		# Copy only the newest MAX_KB rather than the whole file. The live file
		# is only checked every few seconds, so a log burst can push it far past
		# the cap before rotation runs; copying it whole made a "64 KB" file
		# land at 244 KB in testing. Bounding the copy keeps on-disk usage at
		# cap x (keep + 1) no matter how fast the log is produced.
		tail -c $(( MAX_KB * 1024 )) "$LIVE" > "$LIVE.1" 2>/dev/null
	fi

	# Truncate in place: logread keeps its fd and continues appending.
	: > "$LIVE"
	log "rotated, keeping $KEEP generations of ${MAX_KB}KB"
}

size_kb() {
	local f="$1"
	[ -f "$f" ] || { echo 0; return; }
	echo $(( $(wc -c < "$f" 2>/dev/null || echo 0) / 1024 ))
}

# ---------------------------------------------------------------- supervisor -

	run() {
	load_cfg
	mkdir -p "$STATE_DIR" "$DIR"

	mark_boot

	# Clear a messages.old left by an earlier version that let busybox logread
	# rotate the file itself.
	rm -f "$LIVE.old"

	# Start the persister.
	#
	# `-S` is deliberately set far above the on-disk cap. busybox `logread -F`
	# has its own rotation: once the file exceeds -S it renames it to
	# <file>.old and starts fresh. That produced a second, unbounded generation
	# (messages.old) alongside the numbered ones this script manages, so the
	# configured cap did not actually bound disk usage. Giving logread a limit
	# it will not reach leaves rotation entirely to the loop below.
	local pidfile="$STATE_DIR/logread.pid"
	local reader_limit=$(( (MAX_KB * 1024) * 16 ))
	[ "$reader_limit" -lt 16777216 ] && reader_limit=16777216
	rm -f "$pidfile"

	logread -f -F "$LIVE" -S "$reader_limit" -p "$pidfile" >/dev/null 2>&1 &
	local reader=$!

	# If we die, take the reader with us so two readers never fight over the
	# same file (that produced duplicated lines in an earlier prototype).
	#
	# The main loop sleeps in the background and waits for it: a foreground
	# `sleep` makes busybox sh defer the trap until the sleep returns, so a
	# shutdown that waits only a few seconds would kill us before mark_clean
	# ran and every clean reboot would be misreported as a crash.
	trap '[ -n "$reader" ] && kill "$reader" 2>/dev/null; mark_clean; exit 0' TERM INT

	log "started: dir=$DIR cap=${MAX_KB}KB keep=$KEEP"

	while true; do
		sleep 10 &
		wait $!

		# Restart the reader if it died (logd restart, OOM kill).
		if ! kill -0 "$reader" 2>/dev/null; then
			log "reader exited, restarting"
			logread -f -F "$LIVE" -S "$reader_limit" -p "$pidfile" >/dev/null 2>&1 &
			reader=$!
		fi

		# Loop, not a single rotate: a burst between two checks can overshoot the
		# cap by more than one file's worth, and one rotate would leave the live
		# file still over the limit.
		local guard=0
		while [ "$(size_kb "$LIVE")" -ge "$MAX_KB" ] && [ "$guard" -lt 10 ]; do
			rotate
			guard=$((guard + 1))
		done
	done
}

# ------------------------------------------------------------------- misc ----

status() {
	load_cfg

	local live_kb total_kb gen crash_n boot
	live_kb="$(size_kb "$LIVE")"
	total_kb="$live_kb"
	local f
	for f in "$LIVE".[0-9]*; do
		[ -f "$f" ] && total_kb=$(( total_kb + $(size_kb "$f") ))
	done
	gen="$(ls -1 "$LIVE".[0-9]* 2>/dev/null | wc -l)"
	crash_n="$(ls -1 "$DIR"/crash-*.log 2>/dev/null | wc -l)"
	boot="$(cat "$BOOTSTATE" 2>/dev/null)"

	printf 'dir=%s\n' "$DIR"
	printf 'live_kb=%s\n' "$live_kb"
	printf 'total_kb=%s\n' "$total_kb"
	printf 'cap_kb=%s\n' "$MAX_KB"
	printf 'keep=%s\n' "$KEEP"
	printf 'generations=%s\n' "$gen"
	printf 'crash_files=%s\n' "$crash_n"
	printf 'boot_state=%s\n' "${boot:-unknown}"
	printf 'running=%s\n' "$([ -f "$STATE_DIR/logread.pid" ] && echo yes || echo no)"
}

clear_all() {
	load_cfg
	rm -f "$LIVE" "$LIVE".[0-9]* "$DIR"/crash-*.log
	log "all stored logs deleted by request"
}

load_cfg
case "$1" in
	run)    run ;;
	status) status ;;
	rotate) rotate ;;
	clear)  clear_all ;;
	mark-clean) mark_clean ;;
	*) echo "usage: $0 {run|status|rotate|clear|mark-clean}" >&2; exit 1 ;;
esac
