# Fedora release of the base, the kernel and the extra repositories. Raise it when
# all three exist for the next release; the image never changes release by itself.
ARG FEDORA_VERSION=45

# Universal Blue builds: the kernel Bazzite uses, its extra modules, and Homebrew
FROM ghcr.io/ublue-os/akmods:ogc-${FEDORA_VERSION} AS akmods
FROM ghcr.io/ublue-os/akmods-extra:ogc-${FEDORA_VERSION} AS akmods-extra
FROM ghcr.io/ublue-os/brew:latest AS brew

# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /
COPY system_files /system_files
# Bazzite's source code. build_files/bazzite-files.txt lists the files we use. It
# is pinned so that upstream changes are reviewed before they get here.
ADD https://github.com/ublue-os/bazzite/archive/a2658d3d6eac5a6ae3845de0af827b617ee240fd.tar.gz /bazzite.tar.gz

# Base image: Fedora Atomic with KDE, built by the Fedora Atomic Desktops
# maintainers for images like this one. The tag is deliberately not pinned to a
# digest: the daily build must pick up desktop and security updates. A base that no
# longer fits our changes fails the build or the boot test, so it is not published.
FROM quay.io/fedora-remix-atomic-desktops-preview/kde:${FEDORA_VERSION}

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=bind,from=akmods,source=/,target=/tmp/akmods \
    --mount=type=bind,from=akmods-extra,source=/,target=/tmp/akmods-extra \
    --mount=type=bind,from=brew,source=/system_files,target=/tmp/brew \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build.sh

### LINTING
## Verify final image and contents are correct.
RUN bootc container lint
