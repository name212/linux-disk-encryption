# Copyright 2026
# license that can be found in the LICENSE file.

include $(CURDIR)/makefile-git-crypt/include.mk.full.inc
include $(CURDIR)/*.mk

HELP_LIBRARIES_FIRST := true
export HELP_LIBRARIES_FIRST
HELP_LIBRARIES_OUT := $(_INC_MK_GIT_CRYPT_ROOT_DIR),$(CURDIR)
export HELP_LIBRARIES_OUT

