FROM node:22-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash ca-certificates curl git gh openssh-client openssh-server procps sudo \
    build-essential python3 pkg-config \
    libgl1-mesa-dev libx11-dev libxi-dev libxext-dev \
  && rm -rf /var/lib/apt/lists/*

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
