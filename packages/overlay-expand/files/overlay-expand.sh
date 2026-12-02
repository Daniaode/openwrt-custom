#!/bin/sh
# Mount the extra partition at /data so a large disk is actually usable.
#
# Why /data and not a bigger /overlay:
#   fstools' mount_root selects the overlay by looking up the volume named
#   "rootfs_data". On this target that name is only produced by the rootdisk
#   driver, which locates a squashfs-embedded image at a fixed offset inside the
#   rootfs partition. Replacing it needs either a patch to fstools (a core
#   package, and a wrong patch means an unbootable device) or converting the
#   disk to GPT so the partname driver can match a partition named rootfs_data
#   -- but the GRUB core image lives in the post-MBR gap and a GPT conversion
#   overwrites it. Neither is acceptable for a device that must survive
#   upgrades from older versions.
#
#   Mounting the extra space at /data achieves the actual goal (a 20 GB or 50 GB
#   disk is fully usable) without touching the boot path at all.

set -u

LOG_TAG="overlay-expand"
MIN_GROW_MB="${MIN_GROW_MB:-256}"
MARKER=".data-partition"
MOUNTPOINT="/data"

log() { logger -t "$LOG_TAG" "$*" 2>/dev/null; }

cfg() { uci -q get "overlay.$1" 2>/dev/null; }

find_geometry() {
	local rootdev real base loop dname p start size end
	rootdev=$(awk '$2=="/rom" {print $1}' /proc/mounts | head -1)
	[ -n "$rootdev" ] || rootdev=$(awk '$2=="/" && $3=="squashfs" {print $1}' /proc/mounts | head -1)
	[ -n "$rootdev" ] || return 1

	case "$rootdev" in
		/dev/root|rootfs|/dev/rootfs)
			loop=$(awk '$2=="/overlay" && $1 ~ /^\/dev\/loop/ {print $1}' /proc/mounts | head -1)
			[ -n "$loop" ] && rootdev=$(cat "/sys/block/$(basename "$loop")/loop/backing_file" 2>/dev/null)
			;;
	esac
	[ -n "$rootdev" ] || return 1

	rootdev="/dev/${rootdev#/}"
	real=$(readlink -f "$rootdev" 2>/dev/null)
	[ -n "$real" ] && rootdev="$real"

	base=$(basename "$rootdev")
	case "$base" in
		nvme*n*p[0-9]*) base="${base%p*}" ;;
		mmcblk*p[0-9]*) base="${base%p*}" ;;
		sd*|vd*|hd*)    base=$(echo "$base" | sed 's/[0-9]*$//') ;;
	esac
	DISK="/dev/$base"
	[ -b "$DISK" ] || return 1

	dname=$(basename "$DISK")
	[ -d "/sys/block/$dname" ] || return 1

	DISK_SECTORS=$(cat "/sys/block/$dname/size" 2>/dev/null)
	[ -n "$DISK_SECTORS" ] || return 1

	# LAST_END must be the end of the *rootfs* partition, not of the highest
	# partition on the disk. Once a data partition exists it is the highest, and
	# using it here made find_ours look for a partition starting at the end of
	# itself -- it never matched, so a provisioned disk looked unprovisioned and
	# every boot tried to add another partition.
	local rootpart
	rootpart=$(basename "$rootdev")

	LAST_END=0
	LAST_PART=""
	for p in /sys/block/"$dname"/"$dname"*; do
		[ -f "$p/partition" ] || continue
		[ "$(basename "$p")" = "$rootpart" ] || continue
		start=$(cat "$p/start" 2>/dev/null) || continue
		size=$(cat "$p/size" 2>/dev/null) || continue
		LAST_END=$(( start + size ))
		LAST_PART=$rootpart
	done

	[ -n "$LAST_PART" ] || return 1

	# FREE_MB is the space that is not covered by any partition, which is what
	# provision may claim. It is not simply disk_end - rootfs_end: once our data
	# partition exists that gap is filled, and reporting it as free would make
	# provision try to create a second one.
	local maxend=$LAST_END p2 st sz en
	for p2 in /sys/block/"$dname"/"$dname"*; do
		[ -f "$p2/partition" ] || continue
		st=$(cat "$p2/start" 2>/dev/null) || continue
		sz=$(cat "$p2/size" 2>/dev/null) || continue
		en=$(( st + sz ))
		[ "$en" -gt "$maxend" ] && maxend=$en
	done

	FREE_MB=$(( (DISK_SECTORS - maxend) / 2048 ))
	return 0
}

find_ours() {
	local dname p start
	dname=$(basename "$DISK")
	for p in /sys/block/"$dname"/"$dname"*; do
		[ -f "$p/partition" ] || continue
		[ "$(basename "$p")" = "$LAST_PART" ] && continue
		start=$(cat "$p/start" 2>/dev/null) || continue
		if [ "$start" -ge "$LAST_END" ] && [ $(( start - LAST_END )) -lt 4096 ]; then
			echo "/dev/$(basename "$p")"
			return 0
		fi
	done
	return 1
}

foreign_partition() {
	local dname p start
	dname=$(basename "$DISK")
	for p in /sys/block/"$dname"/"$dname"*; do
		[ -f "$p/partition" ] || continue
		[ "$(basename "$p")" = "$LAST_PART" ] && continue
		start=$(cat "$p/start" 2>/dev/null) || continue
		[ "$start" -ge "$LAST_END" ] && [ $(( start - LAST_END )) -lt 4096 ] && continue
		[ "$start" -ge "$LAST_END" ] && { echo "/dev/$(basename "$p")"; return 0; }
	done
	return 1
}

do_provision() {
	find_geometry || { echo "RESULT=no_partitioned_disk"; return 1; }

	ours=$(find_ours 2>/dev/null) || ours=""
	[ -n "$ours" ] && { echo "RESULT=already_expanded DEV=$ours"; return 0; }

	foreign=$(foreign_partition 2>/dev/null) || foreign=""
	if [ -n "$foreign" ]; then
		log "partition $foreign occupies the tail; refusing to add another"
		echo "RESULT=foreign_partition DEV=$foreign"
		return 0
	fi

	[ "$FREE_MB" -ge "$MIN_GROW_MB" ] || { echo "RESULT=no_space FREE_MB=$FREE_MB"; return 0; }

	start_mb=$(( (LAST_END + 2047) / 2048 ))
	log "creating data partition on $DISK at ${start_mb}MB"

	parted -s "$DISK" unit MiB mkpart primary "${start_mb}MiB" 100% 2>/dev/null || {
		log "parted failed"; echo "RESULT=parted_failed"; return 1; }

	partx -u "$DISK" 2>/dev/null
	sleep 1

	newdev=$(find_ours 2>/dev/null) || newdev=""
	[ -n "$newdev" ] || { log "new partition not visible"; echo "RESULT=partition_not_found"; return 1; }

	# block-mount auto-mounts a newly appeared filesystem within a second or two,
	# which makes mkfs.f2fs refuse with "Mounted device!". Unmount and format
	# immediately, retrying, rather than sleeping between the two. Stopping
	# blockd/fstab is not an option: it unmounts /rom too and this script then
	# cannot locate the rootfs.
	local tries=0 mp ok=0
	while [ "$tries" -lt 5 ]; do
		mp=$(awk -v d="$newdev" '$1==d {print $2}' /proc/mounts | head -1)
		[ -n "$mp" ] && umount "$mp" 2>/dev/null
		if mkfs.f2fs -f -l data "$newdev" >/dev/null 2>&1; then
			ok=1; break
		fi
		sleep 1
		tries=$(( tries + 1 ))
	done
	[ "$ok" -eq 1 ] || { log "mkfs failed"; echo "RESULT=mkfs_failed DEV=$newdev"; return 1; }

	# Stamp the filesystem so select can tell it apart from an operator's own
	# partition without relying on the f2fs volume label (f2fslabel ships in a
	# package this image does not include).
	mkdir -p /mnt/.oe-stamp 2>/dev/null
	if mount -t f2fs "$newdev" /mnt/.oe-stamp 2>/dev/null; then
		mkdir -p "/mnt/.oe-stamp/$MARKER"
		sync
		umount /mnt/.oe-stamp 2>/dev/null
	fi
	rmdir /mnt/.oe-stamp 2>/dev/null

	fstab_add "$newdev"

	sync
	echo "RESULT=created DEV=$newdev SIZE_MB=$FREE_MB"
	return 0
}

# Register the partition in fstab so block-mount itself mounts it at /data.
#
# Without this, block-mount's hotplug is what notices the new filesystem, and
# it mounts it at a generic /mnt/sda3 a few seconds into boot -- after this
# script's init hook has already run, so nothing moves it to /data. A fstab
# entry makes /data the intended target from the start, with no race.
fstab_add() {
	local dev="$1" sec
	[ -n "$dev" ] || return 1
	[ -f /etc/config/fstab ] || {
		mkdir -p /etc/config
		touch /etc/config/fstab
	}

	# Already registered?
	for sec in $(uci -q show fstab 2>/dev/null | sed -n 's/^\(fstab\.[^.=]*\)=mount$/\1/p'); do
		[ "$(uci -q get "$sec.device")" = "$dev" ] && return 0
	done

	# The name returned by `uci add` is a bare section name; every set needs the
	# "fstab." prefix or uci rejects it. With -q that rejection is silent, which
	# left an empty `config mount` behind and block-mount then fell back to its
	# anonymous /mnt/sda3 mount.
	sec=$(uci add fstab mount) || return 1
	[ -n "$sec" ] || return 1
	uci set "fstab.$sec.target=/data"
	uci set "fstab.$sec.device=$dev"
	uci set "fstab.$sec.fstype=f2fs"
	uci set "fstab.$sec.enabled=1"
	uci commit fstab
	[ "$(uci -q get "fstab.$sec.target")" = "/data" ] || {
		log "failed to write fstab entry for $dev"
		uci -q delete "fstab.$sec" && uci -q commit fstab
		return 1
	}
	log "registered $dev in fstab as /data"
	return 0
}

do_mount() {
	find_geometry || return 1

	dev=$(find_ours 2>/dev/null) || return 1
	[ -b "$dev" ] || return 1

	mkdir -p "$MOUNTPOINT"
	fstab_add "$dev"

	# Already mounted (second call, or hotplug beat us to it).
	if awk -v d="$dev" '$1==d && $2=="'"$MOUNTPOINT"'" {found=1} END{exit !found}' /proc/mounts; then
		return 0
	fi

	# If block-mount auto-mounted it elsewhere, move it to our mountpoint.
	mp=$(awk -v d="$dev" '$1==d {print $2}' /proc/mounts | head -1)
	if [ -n "$mp" ] && [ "$mp" != "$MOUNTPOINT" ]; then
		umount "$mp" 2>/dev/null
		sleep 1
	fi

	if mount -t f2fs -o rw,noatime "$dev" "$MOUNTPOINT" 2>/dev/null; then
		[ -d "$MOUNTPOINT/$MARKER" ] || log "warning: $dev has no $MARKER stamp"
		log "mounted $dev at $MOUNTPOINT"
		echo "RESULT=mounted DEV=$dev MP=$MOUNTPOINT"
		return 0
	fi

	log "mount of $dev at $MOUNTPOINT failed"
	echo "RESULT=mount_failed DEV=$dev"
	return 1
}

do_status() {
	find_geometry >/dev/null 2>&1 || { echo "state=unknown"; return 1; }
	ours=$(find_ours 2>/dev/null) || ours=""
	if [ -n "$ours" ]; then
		mp=$(awk -v d="$ours" '$1==d {print $2}' /proc/mounts | head -1)
		# df on an unmounted device prints an error, and its last line is then
		# the header -- guard on the mountpoint instead.
		if [ -n "$mp" ]; then
			sz=$(df -h "$mp" 2>/dev/null | awk 'NR==2 {print $2}')
		else
			sz=$(awk -v d="$ours" 'BEGIN{print "-"}')
		fi
		echo "state=expanded device=$ours mount=${mp:-none} size=${sz:-?} free_mb=$FREE_MB"
	else
		echo "state=no_data_partition free_mb=$FREE_MB disk_mb=$(( DISK_SECTORS / 2048 ))"
	fi
}

enabled=$(cfg settings.enabled)
[ -z "$enabled" ] && enabled=1
if [ "$enabled" != "1" ] && [ "${1:-}" != "status" ]; then
	echo "RESULT=disabled"
	exit 0
fi

case "${1:-status}" in
	provision) do_provision ;;
	mount)     do_mount ;;
	status)    do_status ;;
	check)     find_geometry && {
		echo "disk=$DISK total_mb=$(( DISK_SECTORS / 2048 ))"
		echo "last_part=$LAST_PART last_end=$LAST_END free_mb=$FREE_MB"
	} ;;
	*) echo "usage: $0 {provision|mount|status|check}" >&2; exit 1 ;;
esac
