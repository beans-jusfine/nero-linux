# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# A minimal colored prompt for the Arch guest.

export LANG=${LANG:-C.UTF-8}
PS1='\[\033[36m\]\w \[\033[35m\]⇒\[\033[0m\] '
