#!/usr/bin/env bash
# Run the bundle from an exFAT volume, mounted the way a desktop mounts a USB stick
# (everything owned by the user, no symlinks, no Unix permissions), offline.
#
#   test/exfat.sh [bundle-dir]
#
# Needs a privileged container with the host /dev (loop mount) and, once, network access to install exfatprogs
# in it; the test itself runs in a network namespace with only loopback.
set -euo pipefail
cd "$(dirname "$0")/.."
DOCKER=${DOCKER:-docker}
BUNDLE=$(cd "${1:-dist/gemma-portable-test}" && pwd)
IMG=$PWD/work/exfat-test.img
rm -rf "$BUNDLE/state" "$IMG"
truncate -s $(( $(du -sm "$BUNDLE" | cut -f1) + 1024 ))M "$IMG"
trap 'rm -f "$IMG"' EXIT

$DOCKER run --rm --privileged -v /dev:/dev ${DOCKER_RUN_OPTS:-} -e ADD_OPTS="${ADD_OPTS:-}" -e GEMMA_THREADS="${GEMMA_THREADS:-}" -e RUN_UID="$(id -u)" -e RUN_GID="$(id -g)" \
  -v "$IMG":/usb.img -v "$BUNDLE":/src:ro -v "$PWD/test/fixtures":/fixtures:ro -v "$PWD/test/in-container.sh":/in-container.sh:ro \
  debian:12 bash -c '
    set -e
    apt-get update -qq >/dev/null && apt-get install -y -qq exfatprogs iproute2 >/dev/null 2>&1
    mkfs.exfat -L GEMMA /usb.img >/dev/null
    mkdir -p /media/usb /ws /home/u && chown $RUN_UID:$RUN_GID /ws /home/u
    mount -o loop,uid=$RUN_UID,gid=$RUN_GID,fmask=0022,dmask=0022,nosuid,nodev /usb.img /media/usb
    echo "copying the bundle to exFAT..."
    cp -r /src /media/usb/gemma-portable && sync
    ln -s /media/usb/gemma-portable /opt/gemma
    rc=0
    unshare -n bash -c "ip link set lo up && exec setpriv --reuid $RUN_UID --regid $RUN_GID --clear-groups env HOME=/home/u ADD_OPTS=\"$ADD_OPTS\" GEMMA_THREADS=\"$GEMMA_THREADS\" bash -c \"/opt/gemma/gemma verify && bash /in-container.sh\"" || rc=1
    echo "state on exFAT:"; ls /media/usb/gemma-portable/state
    umount /media/usb
    exit $rc
  '
