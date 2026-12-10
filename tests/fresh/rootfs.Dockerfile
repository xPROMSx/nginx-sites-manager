ARG DISTRO
FROM ${DISTRO}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    systemd systemd-sysv systemd-resolved udev dbus openssh-server \
    iproute2 iptables kmod ca-certificates curl python3 openssl \
    && rm -f /etc/ssh/ssh_host_* \
    && rm -rf /var/lib/apt/lists/*
