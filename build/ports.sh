#!/bin/sh

# Copyright (c) 2014-2026 Franco Fichtner <franco@opnsense.org>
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

SELF=ports

. ./common.sh

eval ${PORTSENV}

ARGS=
DEPS=packages
OARGS=${*}

for OPT in BATCH DEPEND DISTFILES MISMATCH PRUNE; do
	VAL=$(eval echo \$${OPT});
	case ${VAL} in
	yes|no)
		;;
	'')
		eval ${OPT}=yes
		;;
	*)
		echo ">>> Syntax error ${OPT}=${VAL}: use 'yes' or 'no'"
		exit 1
		;;
	esac
done

if check_packages ${SELF} ${OARGS}; then
	echo ">>> Step ${SELF} is up to date"
	exit 0
fi

git_branch ${PORTSDIR} ${PORTSBRANCH} PORTSBRANCH
git_branch ${SRCDIR} ${SRCBRANCH} SRCBRANCH

setup_stage ${STAGEDIR} etc

load_config ${CONFIGDIR} ports.conf > ${STAGEDIR}/ports.conf
PORTSLIST=$(list_packages "${PORTSLIST}" ${STAGEDIR}/ports.conf)

sh ./make.conf.sh > ${STAGEDIR}/etc/make.conf

for ARG in ${OARGS}; do
	FLAVOR=${ARG##*@}
	PORT=${ARG%%@*}
	CAT=${ARG%%/*}

	if [ ${CAT} = ${PORT} ]; then
		ARGS="${ARGS} ${ARG}"
		continue
	fi

	MAKE_ARGS="
__MAKE_CONF=${STAGEDIR}/etc/make.conf
PRODUCT_ABI=${PRODUCT_ABI}
"

	if [ ${FLAVOR} != ${PORT} ]; then
		MAKE_ARGS="${MAKE_ARGS} FLAVOR=${FLAVOR}"
	fi

	if [ ! -d ${PORTSDIR}/${PORT} ]; then
		echo ">>> Port directory ${PORT} does not exist"
		exit 1
	fi

	PKGNAME=$(${ENV_FILTER} make -C ${PORTSDIR}/${PORT} \
	    PORTSDIR=${PORTSDIR} ${MAKE_ARGS} -v PKGNAME)
	PKGNAME=${PKGNAME%%-[0-9]*}

	ARGS="${ARGS} ${PKGNAME}"
	PORTSLIST=$(echo "${ARG}
${PORTSLIST}")

	echo ">>> Translated ${ARG} to package ${PKGNAME} and prepended to PORTSLIST"
done

setup_base ${STAGEDIR}
setup_clone ${STAGEDIR} ${PORTSDIR}
setup_clone ${STAGEDIR} ${SRCDIR}
setup_chroot ${STAGEDIR}
[ ${DISTFILES} = "yes" ] && setup_distfiles ${STAGEDIR}

git_switch ${STAGEDIR}${PORTSDIR} ${PORTSBRANCH}
git_switch ${STAGEDIR}${SRCDIR} ${SRCBRANCH}

if [ -n "${RECIPE}" ]; then
	git_recipe ${STAGEDIR} ports PORTSDIGEST
	git_recipe ${STAGEDIR} src SRCDIGEST
fi

if extract_packages ${STAGEDIR}; then
	AUXSET=$(find_set aux)
	if [ -f "${AUXSET}" ]; then
		# XXX reuse .Build markers from the aux set when present
		mkdir -p ${STAGEDIR}${PACKAGESDIR}/Aux ${STAGEDIR}${PACKAGESDIR}/.Build
		tar -C ${STAGEDIR}${PACKAGESDIR}/Aux -xpf ${AUXSET} ./All
		for FILE in $(find ${STAGEDIR}${PACKAGESDIR}/Aux/All -name "*.pkg"); do
			mv ${FILE} ${STAGEDIR}${PACKAGESDIR}/All
			touch ${STAGEDIR}${PACKAGESDIR}/.Build/$(basename ${FILE%-[0-9]*})
		done
		rm -r ${STAGEDIR}${PACKAGESDIR}/Aux
	fi

	if [ ${DEPEND} = "yes" ]; then
		ARGS="${ARGS} ${PRODUCT_CORES} ${PRODUCT_PLUGINS}"
		DEPS="${DEPS} plugins core"
	fi

	remove_packages ${STAGEDIR} ${ARGS}

	if [ ${PRUNE} = "yes" ]; then
		prune_packages ${STAGEDIR}
	fi
fi

if [ ${BATCH} = "no" ]; then
	sed -i '' -e 's/^#DEVELOPER=/DEVELOPER=/' ${STAGEDIR}/etc/make.conf
fi

cat > ${STAGEDIR}/bin/echotime <<EOF
#!/bin/sh
echo "[\$(date '+%Y%m%d%H%M%S')]" \${*}
EOF

chmod 755 ${STAGEDIR}/bin/echotime

echo "ECHO_MSG=echotime" >> ${STAGEDIR}/etc/make.conf

# block SIGINT to allow for collecting port progress (use with care)
trap : 2

RET=

${ENV_FILTER} chroot ${STAGEDIR} /bin/sh -s << EOF || RET=${?}
# create a caching mirror for all temporary package dependencies
mkdir -p ${PACKAGESDIR}-cache ${PACKAGESDIR}/.Build ${PACKAGESDIR}/.Run
cp -R ${PACKAGESDIR}/All ${PACKAGESDIR}-cache/All

echo "${PORTSLIST}
clean.up.post.build" | while read PORT_ORIGIN; do
	FLAVOR=\${PORT_ORIGIN##*@}
	PORT=\${PORT_ORIGIN%%@*}
	MAKE_ARGS="
PACKAGES=${PACKAGESDIR}-cache
PKG_ORIGIN=opnsense/pkg
PRODUCT_ABI=${PRODUCT_ABI}
PRODUCT_ARCH=${PRODUCT_ARCH}
UNAME_r=\$(freebsd-version)
"

	# if pkg is bootstrapped then unstrap it
	if [ -f /usr/local/sbin/pkg ]; then
		pkg set -yaA1
		pkg autoremove -y
	fi

	if [ \${PORT} = "clean.up.post.build" ]; then
		continue
	fi

	if [ \${FLAVOR} != \${PORT} ]; then
		MAKE_ARGS="\${MAKE_ARGS} FLAVOR=\${FLAVOR}"
	fi

	# check whether the package has already been built
	PKGFILE=\$(make -C ${PORTSDIR}/\${PORT} -v PKGFILE \${MAKE_ARGS})
	if [ -f \${PKGFILE} ]; then
		continue
	fi

	# check whether the package is available
	# under a different version number
	PKGNAME=\$(basename \${PKGFILE})
	PKGNAME=\${PKGNAME%%-[0-9]*}
	PKGLINK=${PACKAGESDIR}/Latest/\${PKGNAME}.pkg
	if [ -L \${PKGLINK} ]; then
		PKGFILE=\$(readlink -f \${PKGLINK} || true)
		if [ -f \${PKGFILE} ]; then
			if [ ${MISMATCH} = "no" ]; then
				rm ${PACKAGESDIR}*/All/\$(basename \${PKGFILE})
			else
				PKGVERS=\$(make -C ${PORTSDIR}/\${PORT} -v PKGVERSION \${MAKE_ARGS})
				echo ">>> Skipped \${PKGNAME}-\${PKGVERS} via \${PORT_ORIGIN}" >> /.pkg-msg
				continue
			fi
		fi
	fi

	PKGVERS=\$(make -C ${PORTSDIR}/\${PORT} -v PKGVERSION \${MAKE_ARGS})

	if ! make -C ${PORTSDIR}/\${PORT} install \
	    USE_PACKAGE_DEPENDS=yes \${MAKE_ARGS}; then
		echo ">>> Aborted \${PKGNAME}-\${PKGVERS} via \${PORT_ORIGIN}" >> /.pkg-err

		CONTINUE=

		if [ ${BATCH} = "no" ]; then
			echo ">>> Interactive shell for \${PORT_ORIGIN} (use \"exit 1\" to abort)"
			(cd ${PORTSDIR}/\${PORT}; sh < /dev/tty) || exit 1
			CONTINUE=1
		fi

		if [ -n "${PRODUCT_REBUILD}" -a -z "\${CONTINUE}" ]; then
			exit 1
		fi

		make -C ${PORTSDIR}/\${PORT} clean \${MAKE_ARGS}
		continue
	elif ! CHECK_PLIST=\$(make -C ${PORTSDIR}/\${PORT} check-plist \${MAKE_ARGS} 2>&1); then
		echo ">>> Package list inconsistency for \${PORT_ORIGIN}" >> /.pkg-msg
		echo "\${CHECK_PLIST}" >> /.pkg-msg
	fi

	if [ -n "${PRODUCT_REBUILD}" ]; then
		echo ">>> Rebuilt \${PKGNAME}-\${PKGVERS} via \${PORT_ORIGIN}" >> /.pkg-msg
	fi

	for PKGNAME in \$(pkg query %n); do
		pkg create -no ${PACKAGESDIR}-cache/All \${PKGNAME}
	done

	echo "${PORTSLIST}" | while read PORT_DEPENDS; do
		PORT_DEPENDS=\${PORT_DEPENDS%%@*}
		if [ "\$(echo "\${PORT_DEPENDS}" | grep -c "\.\.\/")" != "0" ]; then
			# normalize the port origin here so it matches below
			PORT_DEPENDS=\$(make -C ${PORTSDIR}/\${PORT_DEPENDS} -v PKGORIGIN \${MAKE_ARGS})
		fi
		PORT_DEPNAME=\$(pkg query -e "%o == \${PORT_DEPENDS}" %n)
		if [ -n "\${PORT_DEPNAME}" ]; then
			echo ">>> Locking package dependency: \${PORT_DEPNAME}"
			pkg set -yA0 \${PORT_DEPNAME}
		fi
	done

	BUILDDEPS=\$(pkg autoremove -qn)

	for PKGID in \$(pkg query '%n-%v'); do
		PKGNAME=\${PKGID%-[0-9]*}
		OLD=\$(find ${PACKAGESDIR}/All -name "\${PKGNAME}-[0-9]*.pkg")
		if [ -n "\${OLD}" ]; then
			if [ ! -f "${PACKAGESDIR}/All/\${PKGID}.pkg" ]; then
				echo ">>> Package inconsistency! old: \$(basename \${OLD%.pkg}) new: \${PKGID}" >> /.pkg-msg
				if [ -n "${RECIPE}" ]; then
					echo ">>> Remove package '\${PKGNAME}' and rerun the build or fix current branch." >> /.pkg-err
					exit 11
				fi
			fi
		else
			cp ${PACKAGESDIR}-cache/All/\${PKGID}.pkg ${PACKAGESDIR}/All
		fi

		if echo "\${BUILDDEPS}" | grep -Fxq "\${PKGID}"; then
			touch ${PACKAGESDIR}/.Build/\${PKGNAME}
		else
			touch ${PACKAGESDIR}/.Run/\${PKGNAME}
		fi
	done

	make -C ${PORTSDIR}/\${PORT} clean \${MAKE_ARGS}
done
EOF

# unblock SIGINT
trap - 2

if [ "${RET}" = "11" ]; then
	# stop before bundling on this particular edge case
	report_packages ${STAGEDIR}
fi

bundle_packages ${STAGEDIR} ${SELF} ${DEPS}
