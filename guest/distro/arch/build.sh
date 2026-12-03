#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# Arch Linux ARMv8-A community image. The pinned bootstrap is built from
# arch.bens.haus packages (ARMv8-A compatible), not the ARMv8.2-only drzee
# repositories. The kw layer and kernel remain shared with other distros.
set -euo pipefail

. "$(dirname "$0")/../../lib/env.sh"
. "$guest/lib/stage.sh"
. "$guest/lib/image.sh"
. "$guest/distro/arch/pins.sh"
umask 022
here="$guest/distro/arch"

if [ -z "${ARCH_TARBALL:-}" ]; then
	ARCH_TARBALL="$dl/$ARCH_TARBALL_NAME"
	fetch_verified "$ARCH_URL" "$ARCH_TARBALL" "$ARCH_SHA256"
fi

stage="$distro_out/arch-root"
normalized="$dl/arch-bootstrap-normalized.tar"
mkdir -p "$stage" "$dl"
rm -rf "$stage"
mkdir -p "$stage"

# The upstream download is zstd-compressed. Normalize its single top-level
# directory while retaining tar ownership, modes, mtimes and hard links for
# mktree.py, which consumes an ordinary tar stream.
raw="$dl/arch-bootstrap.tar"
zstd -q -d -f "$ARCH_TARBALL" -o "$raw"
python3 -I - "$raw" "$normalized" <<'PY'
import sys, tarfile
src, dst = sys.argv[1:]
def clean(name):
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")
with tarfile.open(src, "r:") as inp:
    members = inp.getmembers()
    names = [clean(m.name) for m in members if clean(m.name)]
    first = next((n for n in names if n), "")
    candidate = first.split("/", 1)[0] if first else ""
    root = candidate if candidate and all(n == candidate or n.startswith(candidate + "/") for n in names) else ""
    with tarfile.open(dst, "w", format=tarfile.GNU_FORMAT) as out:
        for member in members:
            name = clean(member.name)
            if root:
                if name == root:
                    continue
                if not name.startswith(root + "/"):
                    raise SystemExit(f"unexpected path in bootstrap: {member.name}")
                member.name = name[len(root) + 1:]
            else:
                member.name = name
            if not member.name:
                continue
            if root and member.islnk():
                target = clean(member.linkname)
                if target.startswith(root + "/"):
                    member.linkname = target[len(root) + 1:]
            stream = inp.extractfile(member) if member.isfile() else None
            out.addfile(member, stream)
PY

# Extract from a separate tar whose directories are temporarily owner-writable.
# Keep $normalized untouched: distro_images/mktree.py needs the upstream modes.
extract_tar="$dl/arch-bootstrap-extract.tar"
python3 -I - "$normalized" "$extract_tar" <<'PY'
import sys, tarfile
src, dst = sys.argv[1:]
with tarfile.open(src, "r:") as inp, tarfile.open(dst, "w", format=tarfile.GNU_FORMAT) as out:
    for member in inp:
        if member.isdir():
            member.mode |= 0o700
        stream = inp.extractfile(member) if member.isfile() else None
        out.addfile(member, stream)
PY
tar -xf "$extract_tar" -C "$stage" --no-same-owner --no-same-permissions
chmod -R u+rwX "$stage"

# Some Arch ARM bootstrap snapshots keep the actual filesystem in a
# root.aarch64/ directory alongside the archive's wrapper entries. Flatten
# that known root layout before applying the guest overlay.
if [ -d "$stage/root.aarch64/etc" ] && [ -d "$stage/root.aarch64/usr" ]; then
	cp -a "$stage/root.aarch64/." "$stage/"
	rm -rf "$stage/root.aarch64"
fi
mkdir -p "$stage/usr/lib"
echo arch > "$stage/usr/lib/kw-distro"

install_tree "$here/rootfs" "$stage"
# Arch normally points /usr/bin/init at systemd; this guest supplies its own PID 1.
mkdir -p "$stage/usr/bin"
ln -sfn /usr/local/sbin/kw-init "$stage/usr/bin/init"
chmod 440 "$stage/etc/sudoers.d/kw-user"
chmod 755 "$stage/usr/local/sbin/kw-init"

# The bootstrap is intentionally minimal: some ARM64 bootstrap builds
# omit the account databases entirely. Seed the standard root records before
# editing accounts, so the rest of the distro setup has predictable inputs.
mkdir -p "$stage/etc" "$stage/root" "$stage/home"
[ -f "$stage/etc/passwd" ] || printf 'root:x:0:0:root:/root:/bin/bash\n' > "$stage/etc/passwd"
[ -f "$stage/etc/group" ] || printf 'root:x:0:\n' > "$stage/etc/group"
[ -f "$stage/etc/shadow" ] || printf 'root:*:19000:0:99999:7:::\n' > "$stage/etc/shadow"
[ -f "$stage/etc/gshadow" ] || printf 'root:!::\n' > "$stage/etc/gshadow"

# The bootstrap may contain the standard alarm account. Replace any uid/gid
# 1000 account so the guest's stable default login remains "user".
for f in passwd shadow gshadow; do
	[ ! -f "$stage/etc/$f" ] || sed -i '/^alarm:/d' "$stage/etc/$f"
done
for f in passwd group gshadow; do
	awk -F: 'BEGIN{OFS=":"} $1 != "alarm" && $3 != 1000 {print}' "$stage/etc/$f" > "$stage/etc/$f.kw"
	mv "$stage/etc/$f.kw" "$stage/etc/$f"
done
rm -rf "$stage/home/alarm"

# Ensure the groups used by the shared desktop/terminal runtime exist.
next_gid=$(awk -F: 'BEGIN{m=1000} $3>m{m=$3} END{print m+1}' "$stage/etc/group")
for g in wheel audio video input users; do
	if ! grep -q "^$g:" "$stage/etc/group"; then
		echo "$g:x:$next_gid:" >> "$stage/etc/group"
		next_gid=$((next_gid + 1))
	fi
done

install_user "$stage" /bin/bash wheel audio video input users
install_readme "$stage" arch NAME="Arch Linux (ARMv8-A)" USERLAND="glibc, pacman" PKG="sudo pacman -S" 	MIRROR="the arch.bens.haus ARMv8-A community" AUTO=0 DISTRO=arch REPO=https://github.com/pithings/unkernel

echo arch > "$stage/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tarch\n::1\tlocalhost ip6-localhost ip6-loopback\n' > "$stage/etc/hosts"
install_common "$stage"
touch "$stage/etc/securetty"
echo 'hvc0' >> "$stage/etc/securetty"

distro_images arch "$stage" "$normalized" "arch-$ARCH_VERSION" "${user_owner[@]}"
