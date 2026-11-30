# Build image for the Linux session daemon (Treemux Server):
#   docker build -t treemux-linux-helper -f scripts/linux-helper/Dockerfile scripts/linux-helper
# Used by scripts/build-linux-helper.sh (default image).
# The official swift image plus the matching Static Linux SDK (fully static
# musl binaries for aarch64 / x86_64) and python3 for the integration test.
# The static SDK release must equal the image's toolchain release (the
# precompiled Foundation modules are version-checked by the compiler).
FROM swift:6.3

ARG STATIC_SDK_VERSION=6.3.3
RUN apt-get update -qq \
 && apt-get install -y -qq python3 file curl ca-certificates >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && curl -sSL -o /tmp/static-sdk.tar.gz \
    "https://download.swift.org/swift-${STATIC_SDK_VERSION}-release/static-sdk/swift-${STATIC_SDK_VERSION}-RELEASE/swift-${STATIC_SDK_VERSION}-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz" \
 && mkdir -p /tmp/ck && cd /tmp/ck && swift package init --type empty >/dev/null 2>&1 \
 && SDK_SHA="$(swift package compute-checksum /tmp/static-sdk.tar.gz)" \
 && cd / && swift sdk install /tmp/static-sdk.tar.gz --checksum "$SDK_SHA" \
 && rm -rf /tmp/static-sdk.tar.gz /tmp/ck \
 && swift sdk list
