# syntax=docker/dockerfile:1
#
# MongoDB for the Raspberry Pi 4 (Cortex-A72, ARMv8.0-A).
#
# Official arm64 builds since 5.0 require ARMv8.2-A and die with "Illegal
# instruction" on a Pi 4. This builds Gentoo's dev-db/mongodb ebuild, which
# already strips MongoDB's -march flags, with -mcpu=cortex-a72 instead.
#
# Targets:
#   runtime (default)  the image: mongod, mongos, the legacy mongo shell, bash
#   binpkg             the Gentoo binary package, for installing on a Gentoo Pi

ARG PORTAGE=gentoo/portage:latest
ARG STAGE3=gentoo/stage3:latest

FROM ${PORTAGE} AS portage

FROM ${STAGE3} AS build
# PV, e.g. 8.0.34. The newest revision of that version is built.
ARG MONGODB_VERSION
ARG JOBS=4

COPY --from=portage /var/db/repos/gentoo /var/db/repos/gentoo

# CFLAGS are reassigned, not COMMON_FLAGS: stage3's make.conf has already
# expanded COMMON_FLAGS into them. The namespace sandboxes need privileges
# that docker build does not grant; the LD_PRELOAD sandbox stays on.
RUN <<EOF
set -eu
cat >> /etc/portage/make.conf <<'CONF'

CFLAGS="-O2 -pipe -mcpu=cortex-a72"
CXXFLAGS="${CFLAGS}"
MAKEOPTS="-j${JOBS}"
FEATURES="-ipc-sandbox -network-sandbox -pid-sandbox -mount-sandbox"
EMERGE_DEFAULT_OPTS="--getbinpkg --quiet-build=y --nospinner"
CONF
sed -i "s/\${JOBS}/${JOBS}/" /etc/portage/make.conf
mkdir -p /etc/portage/package.accept_keywords /etc/portage/package.use /etc/portage/package.license
echo "dev-db/mongodb ~arm64" > /etc/portage/package.accept_keywords/mongodb
echo "dev-db/mongodb SSPL-1" > /etc/portage/package.license/mongodb
echo "dev-db/mongodb ssl" > /etc/portage/package.use/mongodb
EOF

# Dependencies first, in their own layer, mostly from Gentoo's official
# binhost: a failed or changed MongoDB build does not redo them.
RUN getuto && emerge --onlydeps "=dev-db/mongodb-${MONGODB_VERSION}*"

# MongoDB's default allocator on arm64, Google's tcmalloc, maps memory at
# addresses near 2^45. Raspberry Pi kernels give processes 39 bits, so it
# aborts at startup ("MmapAligned() failed"). gperftools' tcmalloc, MongoDB's
# allocator before 8.0, has no such requirement. "system" is the fallback.
ARG ALLOCATOR=tcmalloc-gperf
RUN <<EOF
set -eu
mkdir -p /etc/portage/env/dev-db
cat > /etc/portage/env/dev-db/mongodb <<HOOK
post_src_prepare() {
	sed -i 's|//bazel/config:allocator=auto|//bazel/config:allocator=${ALLOCATOR}|' "\${S}/.bazelrc" || die
	grep -q 'allocator=${ALLOCATOR}' "\${S}/.bazelrc" || die "could not set the allocator"
	grep -q 'allocator=auto' "\${S}/.bazelrc" && die "allocator=auto left in .bazelrc"
	return 0
}
HOOK
cat /etc/portage/env/dev-db/mongodb
EOF

RUN emerge --buildpkg "=dev-db/mongodb-${MONGODB_VERSION}*" || { \
      tail -n 300 /var/tmp/portage/dev-db/mongodb-*/temp/build.log; exit 1; }

# The runtime tree: the binaries and exactly the libraries they load,
# glibc's loader included, so the image does not depend on any distro.
COPY docker-entrypoint.sh /out/usr/local/bin/
RUN <<EOF
set -eu
bins="/usr/bin/mongod /usr/bin/mongos /usr/bin/mongo /bin/bash"
# ldd, not lddtree: lddtree missed GCC's runtime (libatomic in
# /usr/lib/gcc/...), which only the loader's own search finds
if ldd $bins | grep 'not found'; then exit 1; fi
libs=$(ldd $bins | awk '$2 == "=>" && $3 ~ /^\// { print $3 } $1 ~ /^\// && $1 !~ /:$/ { print $1 }' | sort -u)
for f in $bins $libs; do
	cp -L --parents "$f" /out
done
# the loader finds /usr/lib/gcc/... through ld.so.cache only
cp -rL --parents /etc/ld.so.conf /etc/ld.so.conf.d /out
ldconfig -r /out
ln -s bash /out/bin/sh
chmod 0755 /out/usr/local/bin/docker-entrypoint.sh

mkdir -p /out/etc /out/tmp /out/data/db /out/data/configdb
chmod 1777 /out/tmp
getent passwd root mongodb > /out/etc/passwd
getent group root mongodb > /out/etc/group
printf 'passwd: files\ngroup: files\nhosts: files dns\n' > /out/etc/nsswitch.conf
chown mongodb:mongodb /out/data/db /out/data/configdb
EOF

FROM scratch AS binpkg
COPY --from=build /var/cache/binpkgs/dev-db/mongodb/ /

FROM scratch AS runtime
COPY --from=build /out/ /
LABEL org.opencontainers.image.title="mongodb-rpi4" \
      org.opencontainers.image.description="MongoDB built for the Raspberry Pi 4 (ARMv8.0-A, Cortex-A72)" \
      org.opencontainers.image.source="https://github.com/bassdr/mongodb-rpi4" \
      org.opencontainers.image.licenses="SSPL-1.0"
ENV HOME=/tmp
USER mongodb
VOLUME ["/data/db", "/data/configdb"]
EXPOSE 27017
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["mongod"]
