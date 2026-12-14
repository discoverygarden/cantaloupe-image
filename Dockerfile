ARG CANTALOUPE_REMOTE=https://github.com/cantaloupe-project/cantaloupe.git
# renovate: datasource=github-releases depName=cantaloupe-project/cantaloupe
ARG CANTALOUPE_VERSION=5.0.6
# renovate: datasource=github-tags depName=discoverygarden/cantaloupe_configs
ARG CANTALOUPE_CONFIGS_VERSION=v2.3.0
ARG CANTALOUPE_CONFIGS_REMOTE=https://github.com/discoverygarden/cantaloupe_configs.git#${CANTALOUPE_CONFIGS_VERSION}
ARG CANTALOUPE_CONFIGS=/opt/cantaloupe_configs
ARG GEM_PATH=${CANTALOUPE_CONFIGS}/gems

# XXX: jdk is required for (at least) our build stages. Final run could possibly
# swap over to jre, but probably not worth the complexity.
ARG BASE_IMAGE=eclipse-temurin:17-jdk-noble

# renovate: datasource=github-releases depName=libjpeg-turbo/libjpeg-turbo
ARG LIBJPEGTURBO_VERSION=2.1.5.1

ARG CANTALOUPE_UID=101
ARG CANTALOUPE_GID=101

# -----------------------------------
# Cantaloupe WAR building
# -----------------------------------
FROM maven:3.10.2-eclipse-temurin-17-noble AS cantaloupe-build

ARG TARGETARCH
ARG TARGETVARIANT

ARG CANTALOUPE_REMOTE
ARG CANTALOUPE_VERSION

RUN \
  --mount=type=cache,target=/var/lib/apt/lists,sharing=locked,id=debian-apt-lists-$TARGETARCH$TARGETVARIANT \
  --mount=type=cache,target=/var/cache/apt/archives,sharing=locked,id=debian-apt-archives-$TARGETARCH$TARGETVARIANT \
  apt-get update -qqy && apt-get install -qqy --no-install-recommends \
  git

ADD --link $CANTALOUPE_REMOTE#v$CANTALOUPE_VERSION /build/cantaloupe

WORKDIR /build/cantaloupe
ADD --link patches/ patches/
RUN \
  find patches -name "*.patch" -exec git apply {} +

RUN --mount=type=cache,target=/root/.m2 \
 mvn clean package -DskipTests

# ------------------------------------
# JPEGTurbo building
# ------------------------------------
FROM $BASE_IMAGE AS jpegturbo-build

ARG TARGETARCH
ARG TARGETVARIANT

ARG LIBJPEGTURBO_VERSION
ENV LIBJPEGTURBO_VERSION=$LIBJPEGTURBO_VERSION

WORKDIR /tmp

# NOTE: can leave out this piece if you don't need the TurboJpegProcessor
# https://cantaloupe-project.github.io/manual/5.0/processors.html#TurboJpegProcessor
RUN \
  --mount=type=cache,target=/var/lib/apt/lists,sharing=locked,id=debian-apt-lists-$TARGETARCH$TARGETVARIANT \
  --mount=type=cache,target=/var/cache/apt/archives,sharing=locked,id=debian-apt-archives-$TARGETARCH$TARGETVARIANT \
  apt-get update -qqy && apt-get install -qqy cmake g++ make nasm

ADD --link https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/${LIBJPEGTURBO_VERSION}/libjpeg-turbo-${LIBJPEGTURBO_VERSION}.tar.gz ./

RUN tar -xpf libjpeg-turbo-${LIBJPEGTURBO_VERSION}.tar.gz

WORKDIR libjpeg-turbo-${LIBJPEGTURBO_VERSION}

RUN cmake \
  -DCMAKE_INSTALL_PREFIX=/usr \
  -DCMAKE_INSTALL_LIBDIR=/usr/lib \
  -DBUILD_SHARED_LIBS=True \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="$CFLAGS" \
  -DWITH_JPEG8=1 \
  -DWITH_JAVA=1 \
  && make \
  && make install DESTDIR=/tmp/jpegturbo-pkg

# XXX: checkinstall no longer works on Ubuntu noble ("file INSTALL cannot copy
# file"), so package the staged install as a .deb directly. Same output
# filename as before, so the final stage is unchanged.
RUN set -eux; \
  mkdir -p /tmp/jpegturbo-pkg/DEBIAN; \
  printf '%s\n' \
    "Package: libjpeg-turbo" \
    "Version: ${LIBJPEGTURBO_VERSION}-1" \
    "Architecture: ${TARGETARCH}" \
    "Maintainer: discoverygarden <noreply@discoverygarden.ca>" \
    "Depends: libc6" \
    "Description: libjpeg-turbo ${LIBJPEGTURBO_VERSION} (with TurboJPEG Java bindings)" \
    > /tmp/jpegturbo-pkg/DEBIAN/control; \
  dpkg-deb --build /tmp/jpegturbo-pkg "libjpeg-turbo_${LIBJPEGTURBO_VERSION}-1_${TARGETARCH}.deb"

# --------------------------------------
# Cantaloupe delegate gems acquisition.
# --------------------------------------
FROM $BASE_IMAGE AS delegate-gem-acquisition

ARG TARGETARCH
ARG TARGETVARIANT

ARG GEM_PATH

# Update packages and install tools
RUN \
  --mount=type=cache,target=/var/lib/apt/lists,sharing=locked,id=debian-apt-lists-$TARGETARCH$TARGETVARIANT \
  --mount=type=cache,target=/var/cache/apt/archives,sharing=locked,id=debian-apt-archives-$TARGETARCH$TARGETVARIANT \
  apt-get update -qqy && apt-get install -qqy --no-install-recommends \
  rubygems

RUN \
  --mount=type=cache,target=/root/.gem/specs,sharing=locked \
  gem install --no-document --install-dir $GEM_PATH cache_lib

# --------------------------------------
# Reference to the base image as a build stage.
#
# Odd situation of wanting to chown a directory that's provided by the base
# image, without a `RUN chown [...]` invocation.
# --------------------------------------
FROM $BASE_IMAGE AS base

# --------------------------------------
# Main image build.
# --------------------------------------
FROM $BASE_IMAGE

ARG TARGETARCH
ARG TARGETVARIANT
ARG LIBJPEGTURBO_VERSION
ENV LIBJPEGTURBO_VERSION=$LIBJPEGTURBO_VERSION
ARG CANTALOUPE_VERSION
ENV CANTALOUPE_VERSION=$CANTALOUPE_VERSION
ARG CANTALOUPE_CONFIGS
ARG CANTALOUPE_CONFIGS_REMOTE
ENV CANTALOUPE_CONFIGS=$CANTALOUPE_CONFIGS
ENV CANTALOUPE_PROPERTIES=${CANTALOUPE_CONFIGS}/actual_cantaloupe.properties
ARG GEM_PATH
ENV GEM_PATH=$GEM_PATH
ENV JAVA_MEMORY="-Xms1g -Xmx1g"
ARG CANTALOUPE_UID
ARG CANTALOUPE_GID

EXPOSE 8080

# Update packages and install tools
RUN \
  --mount=type=cache,target=/var/lib/apt/lists,sharing=locked,id=debian-apt-lists-$TARGETARCH$TARGETVARIANT \
  --mount=type=cache,target=/var/cache/apt/archives,sharing=locked,id=debian-apt-archives-$TARGETARCH$TARGETVARIANT \
  apt-get update -qqy && apt-get install -qqy --no-install-recommends \
  ffmpeg libopenjp2-tools imagemagick

# NOTE: can leave out this piece if you don't need the TurboJpegProcessor
# https://cantaloupe-project.github.io/manual/5.0/processors.html#TurboJpegProcessor
RUN \
  --mount=type=bind,target=/tmp/jpegturbo-build,from=jpegturbo-build \
  dpkg -i /tmp/jpegturbo-build/tmp/libjpeg-turbo-${LIBJPEGTURBO_VERSION}/libjpeg-turbo_${LIBJPEGTURBO_VERSION}-1_${TARGETARCH}.deb

WORKDIR /opt/libjpeg-turbo/lib
RUN ln -s /usr/lib/libturbojpeg.so

# Run non privileged
RUN addgroup --system cantaloupe --gid $CANTALOUPE_GID \
  && adduser --system cantaloupe --ingroup cantaloupe --uid $CANTALOUPE_UID

# Copy ImageMagick policy. Ubuntu noble packages ImageMagick 6, which reads
# /etc/ImageMagick-6/policy.xml; the IM7 path is never read (test/smoke.sh checks
# that the policy limits apply).
COPY --link imagemagick_policy.xml /etc/ImageMagick-6/policy.xml

USER cantaloupe

# Cantaloupe configs
COPY --link --chown=$CANTALOUPE_UID:$CANTALOUPE_GID --from=delegate-gem-acquisition ${GEM_PATH}/ ${GEM_PATH}/
ADD --link --chown=$CANTALOUPE_UID:$CANTALOUPE_GID $CANTALOUPE_CONFIGS_REMOTE ${CANTALOUPE_CONFIGS}/
COPY --link --chown=$CANTALOUPE_UID:$CANTALOUPE_GID actual_cantaloupe.properties info.yaml ${CANTALOUPE_CONFIGS}/

WORKDIR /var/cache/cantaloupe
WORKDIR /var/log/cantaloupe

# renovate: datasource=github-release-attachments depName=prometheus/jmx_exporter
ARG JMX_EXPORTER_VERSION=1.7.0
ARG JMX_EXPORTER_DIGEST=sha256:0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9
WORKDIR /jmx
ADD \
  --link \
  --chmod=644 \
  --checksum=$JMX_EXPORTER_DIGEST \
  https://github.com/prometheus/jmx_exporter/releases/download/$JMX_EXPORTER_VERSION/jmx_prometheus_javaagent-$JMX_EXPORTER_VERSION.jar jmx_prometheus_javaagent.jar
COPY --chmod=644 jmx.yml ./

# Get and unpack Cantaloupe release archive
WORKDIR /cantaloupe
COPY --link --chown=$CANTALOUPE_UID:$CANTALOUPE_GID --from=cantaloupe-build /build/cantaloupe/target/cantaloupe-${CANTALOUPE_VERSION}.jar cantaloupe.jar
COPY --link --chown=$CANTALOUPE_UID:$CANTALOUPE_GID --chmod=500 <<-'EOS' entrypoint.sh
#!/bin/bash
exec java $JAVA_MEMORY \
  -javaagent:/jmx/jmx_prometheus_javaagent.jar=3001:/jmx/jmx.yml \
  -server \
  -Djava.awt.headless=true \
  -Dcantaloupe.config=${CANTALOUPE_PROPERTIES} \
  -Dsoftware.amazon.awssdk.http.service.impl=software.amazon.awssdk.http.urlconnection.UrlConnectionSdkHttpService \
  -jar cantaloupe.jar

EOS

CMD ["./entrypoint.sh"]

# --------------------------------------
# Package manifest: prints every installed package to the build log as
#   DGI-PKG <arch> <type> <name> <version>
# so security checks can read versions from the image build's job log.
# deb lines add the source package and source version, apk lines the origin
# (CVE databases index distro packages by source name); a jar whose file name
# has no version adds Implementation-Version/Bundle-Version from its manifest.
# Keep this as the last step of the final stage.
# --------------------------------------
RUN a=$(uname -m); \
  dpkg-query -W -f='${Package} ${Version} ${source:Package} ${source:Version}\n' | sed "s/^/DGI-PKG $a deb /"; \
  find / -xdev -name '*.jar' 2>/dev/null | while read -r f; do \
    v=; case "${f##*/}" in *-[0-9]*.jar) ;; *) v=$( ( \
      unzip -p "$f" META-INF/MANIFEST.MF || /tmp/dgi-bb/busybox unzip -p "$f" META-INF/MANIFEST.MF || \
      python3 -c 'import sys, zipfile; sys.stdout.write(zipfile.ZipFile(sys.argv[1]).read("META-INF/MANIFEST.MF").decode("latin-1"))' "$f" || \
      (d=$(mktemp -d) && cd "$d" && jar xf "$f" META-INF/MANIFEST.MF && cat META-INF/MANIFEST.MF; rm -rf "$d") \
      ) 2>/dev/null | tr -d '\r' | awk -F': *' '$1 == "Implementation-Version" && i == "" {i = $2} $1 == "Bundle-Version" && b == "" {b = $2} END {v = (i != "" ? i : b); split(v, t, " "); print t[1]}' );; esac; \
    echo "DGI-PKG $a jar $f${v:+ $v}"; \
  done; \
  j=${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")}; \
  [ -f "$j/release" ] && (. "$j/release"; echo "DGI-PKG $a jdk $j ${JAVA_RUNTIME_VERSION:-$JAVA_VERSION} $(echo "${IMPLEMENTOR_VERSION:-$IMPLEMENTOR}" | tr ' ' _)"); \
  true
