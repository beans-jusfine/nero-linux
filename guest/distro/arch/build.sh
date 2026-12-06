#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# Official Arch Linux ARM Generic AArch64 userspace. Unkernel supplies its
# own kernel and PID 1; the upstream image is only the root filesystem.
set -euo pipefail

. "$(dirname "$0")/../../lib/env.sh"
. "$guest/lib/stage.sh"
. "$guest/lib/image.sh"
. "$guest/distro/arch/pins.sh"
umask 022
here="$guest/distro/arch"

if [ -z "${ARCH_TARBALL:-}" ]; then
	ARCH_TARBALL="$dl/$ARCH_TARBALL_NAME"
fi
ARCH_SIGNATURE="${ARCH_TARBALL}.sig"
if [ ! -s "$ARCH_TARBALL" ] || [ "${ARCH_REFRESH:-0}" = 1 ]; then
	mkdir -p "$dl"
	curl -fL --retry 3 -o "$ARCH_TARBALL.part" "$ARCH_URL"
	mv "$ARCH_TARBALL.part" "$ARCH_TARBALL"
fi
if [ ! -s "$ARCH_SIGNATURE" ] || [ "${ARCH_REFRESH:-0}" = 1 ]; then
	curl -fL --retry 3 -o "$ARCH_SIGNATURE.part" "$ARCH_SIG_URL"
	mv "$ARCH_SIGNATURE.part" "$ARCH_SIGNATURE"
fi

# Verify the official detached signature against the signing-key fingerprint
# published by Arch Linux ARM. A checksum alone is not an authenticity check.
mkdir -p "$dl"
gpg_home="$(mktemp -d "$dl/archlinuxarm-gpg.XXXXXX")"
chmod 700 "$gpg_home"
cleanup_gpg() { rm -rf "$gpg_home"; }

# Pacman hook directories are additive: --hookdir alone does not suppress
# the target's built-in /usr/share/libalpm/hooks. Temporarily empty both
# target hook locations while installing packages under QEMU, so ARM hook
# executables are not launched directly by the x86_64 host.
hook_dirs=()
disable_hook_dir() {
	local dir=$1
	local backup="${dir}.kw-build-disabled"
	if [ -d "$dir" ]; then
		rm -rf "$backup"
		mv "$dir" "$backup"
		mkdir -p "$dir"
		hook_dirs+=("$dir")
	fi
}
restore_hook_dirs() {
	local dir backup
	for dir in "${hook_dirs[@]}"; do
		backup="${dir}.kw-build-disabled"
		if [ -d "$backup" ]; then
			# Keep any updated hooks installed by pacman; restore only
			# the original hooks that were not replaced.
			cp -an "$backup/." "$dir/" 2>/dev/null || true
			rm -rf "$backup"
		fi
	done
}
trap 'restore_hook_dirs; cleanup_gpg' EXIT
gpg --homedir "$gpg_home" --batch --keyserver hkps://keyserver.ubuntu.com \
	--recv-keys "$ARCH_SIGNING_KEY"
fingerprint="$(gpg --homedir "$gpg_home" --batch --with-colons --fingerprint \
	"$ARCH_SIGNING_KEY" | awk -F: '$1 == "fpr" { print $10; exit }')"
[ "$fingerprint" = "$ARCH_SIGNING_KEY" ] || {
	echo "Arch Linux ARM signing-key fingerprint mismatch: $fingerprint" >&2
	exit 1
}
gpg --homedir "$gpg_home" --batch --verify "$ARCH_SIGNATURE" "$ARCH_TARBALL"

stage="$distro_out/arch-root"
normalized="$dl/arch-bootstrap-normalized.tar"
mkdir -p "$stage" "$dl"
rm -rf "$stage"
mkdir -p "$stage"

# Normalize the official gzip tarball's leading ./ paths for mktree.py,
# retaining ownership, modes, mtimes and hard links in the tar stream.
python3 -I - "$ARCH_TARBALL" "$normalized" <<'PY'
import sys, tarfile
src, dst = sys.argv[1:]
def clean(name):
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")
with tarfile.open(src, "r:gz") as inp:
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

# The shared kw layer's /usr/lib/kw/bin/wland launcher expects this relay
# at /usr/lib/kw/wlandr. Keep it in the Arch image itself: Wayland boot
# must not depend on the Debian image being installed or selected.
mkdir -p "$stage/usr/lib/kw"
fetch_verified "$WLANDR_URL" "$dl/$WLANDR_TARBALL" "$WLANDR_SHA256"
tar -xzf "$dl/$WLANDR_TARBALL" -O wlandr > "$stage/usr/lib/kw/wlandr"
chmod 755 "$stage/usr/lib/kw/wlandr"
# Arch normally points /usr/bin/init at systemd; this guest supplies its own PID 1.
mkdir -p "$stage/usr/bin"
ln -sfn /usr/local/sbin/kw-init "$stage/usr/bin/init"
chmod 440 "$stage/etc/sudoers.d/kw-user"
chmod 755 "$stage/usr/local/sbin/kw-init"

# Install sudo into the image using the target's own pacman under QEMU
# user-mode emulation. Run QEMU as host root so pacman can write root-owned
# files into the image; GitHub-hosted runners may prohibit user namespaces.
# Package signatures are verified on the host against the Arch Linux ARM
# build-system key before pacman is allowed to install them.
qemu="${QEMU_AARCH64:-$(command -v qemu-aarch64 || command -v qemu-aarch64-static || true)}"
[ -n "$qemu" ] && [ -x "$qemu" ] && command -v sudo >/dev/null 2>&1 || {
	echo "arch: qemu-aarch64 and sudo are required to install signed packages into the AArch64 rootfs" >&2
	exit 1
}
pkg_cache="$dl/arch-sudo-packages"
empty_hooks="$dl/arch-empty-hooks"
pacman_conf="$dl/arch-pacman-build.conf"
rm -rf "$pkg_cache"
mkdir -p "$pkg_cache" "$empty_hooks"
cat > "$pacman_conf" <<EOF
[options]
Architecture = aarch64
SigLevel = Never
LocalFileSigLevel = Never
# Do not extract package-provided hooks: they would execute ARM binaries
# on the x86_64 build host after the package transaction.
NoExtract = usr/share/libalpm/hooks/*
NoExtract = etc/pacman.d/hooks/*

[core]
Server = http://fl.us.mirror.archlinuxarm.org/\$arch/\$repo
EOF

# Download sudo and the keyring, plus only the installed packages that still
# depend on OpenSSL 3. The current repository's OpenSSL 4 transition requires
# rebuilding these direct consumers; avoid a blanket -Syu of the whole rootfs.
# This is download-only; packages are verified before the install step.
sudo "$qemu" -L "$stage" "$stage/usr/bin/pacman" \
	--root "$stage" --dbpath "$stage/var/lib/pacman" --cachedir "$pkg_cache" \
	--config "$pacman_conf" --hookdir "$empty_hooks" --noconfirm -Syw \
	sudo archlinuxarm-keyring cryptsetup curl libarchive libngtcp2 libsasl openssh openssl-3 pacman

packages=("$pkg_cache"/*.pkg.tar.*)
[ -e "${packages[0]}" ] || { echo "arch: pacman downloaded no packages" >&2; exit 1; }
for pkg in "${packages[@]}"; do
	sig="$pkg.sig"
	curl -fL --retry 3 -o "$sig" "$ARCH_CORE_URL/${pkg##*/}.sig"
	status="$(gpg --homedir "$gpg_home" --batch --status-fd 1 --verify "$sig" "$pkg" 2>/dev/null)" || {
		echo "arch: invalid package signature: ${pkg##*/}" >&2
		exit 1
	}
	printf '%s\n' "$status" | awk -v f="$ARCH_SIGNING_KEY" '$1 == "[GNUPG:]" && $2 == "VALIDSIG" && ($3 == f || $NF == f) { ok=1 } END { exit !ok }' || {
		echo "arch: package was not signed by the Arch Linux ARM build key: ${pkg##*/}" >&2
		exit 1
	}
done

# Keep pacman's local package database accurate. Hooks and scriptlets are
# disabled because this is an offline image assembly; refresh the linker cache
# explicitly after installing the verified packages.
disable_hook_dir "$stage/usr/share/libalpm/hooks"
disable_hook_dir "$stage/etc/pacman.d/hooks"
sudo "$qemu" -L "$stage" "$stage/usr/bin/pacman" \
	--root "$stage" --dbpath "$stage/var/lib/pacman" --cachedir "$pkg_cache" \
	--config "$pacman_conf" --hookdir "$empty_hooks" --noconfirm --noscriptlet \
	-U "${packages[@]}"
restore_hook_dirs
[ -x "$stage/usr/bin/sudo" ] || { echo "arch: sudo package did not install /usr/bin/sudo" >&2; exit 1; }
sudo chmod 4755 "$stage/usr/bin/sudo"
if [ -x "$stage/usr/bin/ldconfig" ]; then
	sudo "$qemu" -L "$stage" "$stage/usr/bin/ldconfig" -r "$stage"
fi
# QEMU ran as host root and pacman created root-owned files. Return the
# staging tree to the runner so the remaining image assembly can edit it;
# mktree.py assigns root:root by default and applies explicit --owner rules.
sudo chown -R "$(id -u):$(id -g)" "$stage"
cleanup_gpg
trap - EXIT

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
# The terminal starts an interactive non-login Bash in some launch paths, so
# /etc/profile.d/kw-prompt.sh is not guaranteed to be sourced. Override the
# upstream Arch PS1 in the default user's .bashrc as well, hiding user@arch.
cat >> "$stage/home/user/.bashrc" <<'EOF'
# NERO: keep the terminal prompt distro-neutral.
PS1='\[\033[36m\]\w \[\033[35m\]⇒\[\033[0m\] '
EOF
install_readme "$stage" arch NAME="Arch Linux ARM (AArch64)" USERLAND="glibc, pacman" PKG="sudo pacman -S" MIRROR="the official Arch Linux ARM repositories" AUTO=0 DISTRO=arch REPO=https://github.com/pithings/unkernel

echo arch > "$stage/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tarch\n::1\tlocalhost ip6-localhost ip6-loopback\n' > "$stage/etc/hosts"
install_common "$stage"
touch "$stage/etc/securetty"
echo 'hvc0' >> "$stage/etc/securetty"

# Trim files not needed by this kernel-independent guest.
rm -rf "$stage/boot" "$stage/usr/share/man" "$stage/usr/share/doc" \
       "$stage/usr/share/info" "$stage/usr/lib/firmware/nvidia"
find "$stage/usr/share/locale" -mindepth 1 -maxdepth 1 \
        ! -name en_US ! -name C -exec rm -rf {} +

distro_images arch "$stage" "$normalized" "arch-$ARCH_VERSION" "${user_owner[@]}" --owner usr/bin/sudo=0:0 --mode usr/bin/sudo=4755
