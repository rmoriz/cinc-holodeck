# Workstation image: Cinc Workstation with an ssh-agent, used to run knife
# against the stack with either ssh-agent signing or a local key file.
#
# There is no init system here. The entrypoint starts ssh-agent, stages the
# credentials the seed wrote and imports the private key, then keeps the
# container alive for `docker compose exec`.
#
# Everything runs as root: the box is disposable and only talks to the local
# stack.
ARG BASE_IMAGE=debian:trixie
FROM ${BASE_IMAGE}

ARG CINC_WORKSTATION_VERSION=26.4.0
# Mirror installer: resolves the release metadata upstream, then fetches the
# package blob from ghcr.io/rmoriz/cinc-mirror. Falls back to the upstream URL
# if the mirror cannot serve it.
ARG CINC_INSTALL_URL=https://cinc-mirror.github.io/install.sh

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        bash-completion \
        emacs-nox \
        git \
        gnupg \
        less \
        nano \
        openssh-client \
        procps \
        tmux \
        vim \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    && install -d \
        /root/work \
        /root/work/.chef

# Install the pinned Cinc Workstation release through the Cinc mirror script.
RUN set -eux; \
    export DEBIAN_FRONTEND=noninteractive; \
    curl -fsSL "$CINC_INSTALL_URL" -o /tmp/cinc-install.sh; \
    bash /tmp/cinc-install.sh \
        -P cinc-workstation \
        -c stable \
        -v "$CINC_WORKSTATION_VERSION"; \
    rm -f /tmp/cinc-install.sh; \
    knife --version

COPY workstation-prepare.sh /usr/local/bin/workstation-prepare
COPY entrypoint.sh /usr/local/bin/workstation-entrypoint
COPY bashrc /root/.bashrc
COPY apply-gem-patch apply-chef-patch apply-knife-patch apply-ohai-patch \
     apply-mixlib-patch /root/work/
COPY bootstrap-node /root/work/bootstrap-node
COPY cinc-signing /root/work/cinc-signing
RUN chmod 0755 /usr/local/bin/workstation-prepare \
              /usr/local/bin/workstation-entrypoint \
              /root/work/apply-gem-patch \
              /root/work/apply-chef-patch \
              /root/work/apply-knife-patch \
              /root/work/apply-ohai-patch \
              /root/work/apply-mixlib-patch \
              /root/work/bootstrap-node \
              /root/work/cinc-signing \
    && ln -sf /root/work/apply-gem-patch /usr/local/bin/apply-gem-patch \
    && ln -sf /root/work/apply-chef-patch /usr/local/bin/apply-chef-patch \
    && ln -sf /root/work/apply-knife-patch /usr/local/bin/apply-knife-patch \
    && ln -sf /root/work/apply-ohai-patch /usr/local/bin/apply-ohai-patch \
    && ln -sf /root/work/apply-mixlib-patch /usr/local/bin/apply-mixlib-patch \
    && ln -sf /root/work/bootstrap-node /usr/local/bin/bootstrap-node \
    && ln -sf /root/work/cinc-signing /usr/local/bin/cinc-signing

# Every exec session starts here.
WORKDIR /root/work

# knife 19 only reads knife.rb through KNIFE_HOME, not through HOME alone. The
# config lives in /root/work so it sits next to the project files and is
# visible in the interactive shell.
ENV KNIFE_HOME=/root/work/.chef

# Fixed socket path so `docker compose exec` sessions inherit a working
# SSH_AUTH_SOCK from the container environment, not from the entrypoint shell.
ENV SSH_AUTH_SOCK=/run/ssh-agent.sock

# Prepare once, then sleep so exec sessions have a container to attach to.
ENTRYPOINT ["/usr/local/bin/workstation-entrypoint"]
