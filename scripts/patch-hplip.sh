#!/bin/sh
# Prepare the upstream HPLIP source for the Printer Application.
#
# Usage: patch-hplip.sh <debian-patches-dir> <our-patches-dir>
# Run it in the unpacked HPLIP source directory.
#
# Applies Debian's patch series. A patch with the same name in our directory
# replaces Debian's version, and patches listed in "skip" are left out.
set -eu

debian=$1
ours=$2

# Debian's patches expect uncompressed PPD files
find . -name '*.ppd.gz' -exec gunzip -f {} +

# Never build with or ship HP's proprietary and prebuilt binaries
rm -rf prnt/plugins prnt/hpcups/libImageProcessor-*.so locatedriver

sed -e 's/[[:space:]]*#.*//' -e '/^$/d' "$debian/series" | while read -r name; do
    if sed 's/[[:space:]]*#.*//' "$ours/skip" | grep -qxF "$name"; then
        echo "skipped: $name"
        continue
    fi
    if [ -f "$ours/$name" ]; then
        echo "updated: $name"
        file=$ours/$name
    else
        file=$debian/$name
    fi
    patch -p1 -f -s --no-backup-if-mismatch < "$file" || {
        echo "FAILED: $name" >&2
        exit 1
    }
done

for file in "$ours"/app-*.patch; do
    echo "app:     ${file##*/}"
    patch -p1 -f -s --no-backup-if-mismatch < "$file"
done
