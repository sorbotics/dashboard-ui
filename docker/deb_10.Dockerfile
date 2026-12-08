# Builds the 10.4.19 transit .deb for GitLab CI (see .gitlab-ci.yml).
# Replaces the ci-cd template's Dockerfile.builder.deb, which requires
# /set_arch.sh and /deb_build.sh in the packager image.
ARG PACKAGER_IMAGE
FROM ${PACKAGER_IMAGE} AS builder

ARG PACKAGE_ARCH

WORKDIR /project
COPY . .

# Newer Node images no longer bundle yarn; plugins/ae3e-plotly-panel needs it.
RUN command -v yarn >/dev/null 2>&1 || npm install -g yarn

RUN chmod +x deb_build_10.sh plugins/build-plugins.sh \
  && PACKAGE_ARCH="${PACKAGE_ARCH}" ./deb_build_10.sh

RUN mkdir -p /out \
  && mv ./*.deb /out/

FROM scratch AS package
COPY --from=builder /out/ /
