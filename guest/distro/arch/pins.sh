# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# Official Arch Linux ARM Generic AArch64 root filesystem.
# The archive is authenticated with the project's published signing key;
# see https://archlinuxarm.org/about/package-signing.
ARCH_VERSION=latest
ARCH_TARBALL_NAME="ArchLinuxARM-aarch64-latest.tar.gz"
ARCH_URL="http://os.archlinuxarm.org/os/$ARCH_TARBALL_NAME"
ARCH_SIG_URL="$ARCH_URL.sig"
ARCH_SIGNING_KEY=68B3537F39A313B3E574D06777193F152BDBE6A6
ARCH_CORE_URL="http://fl.us.mirror.archlinuxarm.org/aarch64/core"

# wland's static aarch64 relay, shared protocol with the base layer's
# /usr/lib/kw/bin/wland launcher. Arch carries it in its own image so
# kw.wayland=1 can start the relay without depending on Debian being present.
WLANDR_VERSION=v0.1.0-261125-0023837
WLANDR_TARBALL="wlandr-link-$WLANDR_VERSION-linux-arm64.tar.gz"
WLANDR_URL="https://github.com/pithings/wland/releases/download/$WLANDR_VERSION/wlandr-link-linux-arm64.tar.gz"
WLANDR_SHA256=135b4cc69996a9ee443ceda8b7122c2d9ede9101ef38c8db61a94775636baadd
