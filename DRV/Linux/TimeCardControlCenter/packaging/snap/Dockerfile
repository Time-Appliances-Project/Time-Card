FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl libgtk-4-dev libadwaita-1-dev build-essential pkg-config xvfb xauth dbus-x11 openssh-client linuxptp ethtool python3 rustup && rm -r /var/lib/apt/lists
RUN apt-get update && apt-get install -y --no-install-recommends libgtk-3-dev libwebkit2gtk-4.1-dev libsecret-1-dev libpulse-dev nodejs npm python3-usb python3-cryptography libusb-1.0-0
RUN rustup set auto-self-update disable && rustup toolchain install 1.93.0 --profile minimal --component rustfmt,clippy
WORKDIR /src/DRV/Linux/TimeCardControlCenter
CMD ["bash", "packaging/snap/stage.sh"]
RUN sed -i "s/^Types: deb$/Types: deb deb-src/" /etc/apt/sources.list.d/ubuntu.sources && apt-get update >/dev/null && mkdir -p /sources && cd /sources && apt-get source --download-only linuxptp="$(dpkg-query -W -f='${Version}' linuxptp)" ethtool="$(dpkg-query -W -f='${Version}' ethtool)"
