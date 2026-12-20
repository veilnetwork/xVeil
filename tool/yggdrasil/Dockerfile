FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc
# The container gets its own TUN interface from Docker. Skip the package
# post-install hook that tries to load a host kernel module.
RUN apk add --no-cache --no-scripts yggdrasil socat iproute2
