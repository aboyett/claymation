FROM node:22-bookworm-slim@sha256:c88745c2d38bc82ba20d2bdfdb18423b1d2b8968dbcfc6dbae140044ed14b31e

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash=5.2.15-2+b13 \
    ca-certificates=20250419~deb12u2 \
    curl=7.88.1-10+deb12u15 \
    git=1:2.39.5-0+deb12u3 \
    gh=2.23.0+dfsg1-1 \
    openssh-client=1:9.2p1-2+deb12u10 \
    openssh-server=1:9.2p1-2+deb12u10 \
    procps=2:4.0.2-3 \
    sudo=1.9.13p3-1+deb12u4 \
    build-essential=12.9 \
    python3=3.11.2-1+b1 \
    pkg-config=1.8.1-1 \
    libgl1-mesa-dev=22.3.6-1+deb12u2 \
    libx11-dev=2:1.8.4-2+deb12u2 \
    libxi-dev=2:1.8-1+b1 \
    libxext-dev=2:1.3.4-1+b1 && rm -rf /var/lib/apt/lists/*

RUN useradd -m -s /bin/bash orca \
  && printf 'orca ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/orca \
  && chmod 0440 /etc/sudoers.d/orca \
  && mkdir -p /run/sshd /etc/ssh/sshd_config.d \
  && printf '%s\n' \
    'PubkeyAuthentication yes' \
    'PasswordAuthentication no' \
    'KbdInteractiveAuthentication no' \
    'PermitRootLogin no' \
    'PrintMotd no' \
    > /etc/ssh/sshd_config.d/10-orca.conf \
  && rm -f /etc/ssh/ssh_host_*

RUN mkdir -p /opt/opencode \
  && curl -fsSL https://opencode.ai/v2/install -o /tmp/opencode-install.sh \
  && echo "46db1938207f40fa82c49e5c3ea55e774e3fc684eda4f0567a3e8b4ee036397b  /tmp/opencode-install.sh" | sha256sum -c - \
  && HOME=/opt/opencode bash /tmp/opencode-install.sh --no-modify-path --version 2.5.1 \
  && ln -s /opt/opencode/.opencode/bin/opencode /usr/local/bin/opencode \
  && rm -f /tmp/opencode-install.sh \
  && opencode --version

COPY opencode-config.json /home/orca/.config/opencode/opencode.json
RUN chown -R orca:orca /home/orca/.config

COPY orca-docker-ssh-entrypoint /usr/local/bin/orca-docker-ssh-entrypoint
RUN chmod 755 /usr/local/bin/orca-docker-ssh-entrypoint

EXPOSE 22
ENTRYPOINT ["/usr/local/bin/orca-docker-ssh-entrypoint"]
