#!/bin/sh

# Copyright (c) 2026 Franco Fichtner <franco@opnsense.org>
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
#
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
#
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
# ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
# ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
# FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
# OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
# HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
# LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
# OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
# SUCH DAMAGE.

set -e

SELF=review

. ./common.sh

if [ -z "${RECIPE}" ]; then
	echo ">>> Need a RECIPE to continue" >&2
	exit 1
fi

[ -z "${1}" ] && verify_recipe

review_out()
{
	local PATTERN="$(printf '\013')^From.[0-9a-f]{40}.*"

	if which delta > /dev/null 2>&1; then
		# package name is "git-delta"
		delta --color-only --syntax-theme=none --paging=always \
		    --pager="less -R -p '${PATTERN}'"
	else
		less -R -p "${PATTERN}"
	fi
}

mbox_out()
{
	if [ -f ${RECIPEDIR}/${1} ]; then
		cat ${RECIPEDIR}/${1}
	else
		git -C ${2} --no-pager -c promisor.quiet=true \
		    format-patch -1 --stdout ${1}
	fi
}

(
	for MOD in ${PORTSMOD}; do
		mbox_out ${MOD} ${PORTSDIR}
	done
	for MOD in ${PLUGINSMOD}; do
		mbox_out ${MOD} ${PLUGINSDIR}
	done
	for MOD in ${COREMOD}; do
		mbox_out ${MOD} ${COREDIR};
	done
) | review_out
