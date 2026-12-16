FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e AS desktop
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    mv /etc/apt/apt.conf.d/docker-clean /tmp/docker-clean && \
    apt-get -o Acquire::Retries=5 update && \
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=6 -o Acquire::http::Timeout=15 install -y --no-install-recommends \
    xvfb x11-utils x11-xserver-utils openbox dbus-x11 xauth xclip fonts-noto-cjk \
    ca-certificates libx11-6 libxext6 libxfixes3 libxtst6 libjpeg62-turbo \
    libxcomposite1 libxdamage1 libxrandr2 libxkbcommon-x11-0 libxkbcommon0 \
    libxcb-cursor0 libxcb-shape0 libxcb-icccm4 libxcb-image0 libxcb-keysyms1 \
    libxcb-randr0 libxcb-render-util0 libxcb-xinerama0 libxcb-xkb1 libxcb-util1 \
    libglib2.0-0 libgtk-3-0 libatk-bridge2.0-0 libcups2 libnss3 libasound2 \
    libdrm2 libgbm1 libxss1 libsm6 libgl1 libgl1-mesa-dri libegl1 \
    libpulse0 libnotify4 libsecret-1-0 libatomic1 libgssapi-krb5-2 libopengl0 \
    libqt5core5a libdbus-1-3 libtiff6 libgdk-pixbuf-2.0-0 lsb-release \
    && mv /tmp/docker-clean /etc/apt/apt.conf.d/docker-clean && rm -rf /var/lib/apt/lists/*
RUN groupadd -g 1101 wechat && useradd --create-home --uid 1101 --gid 1101 -s /bin/sh wechat
FROM desktop AS sdk
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    mv /etc/apt/apt.conf.d/docker-clean /tmp/docker-clean && \
    sed -i 's|http://deb.debian.org|https://deb.debian.org|g' /etc/apt/sources.list.d/debian.sources && apt-get -o Acquire::Retries=3 update && \
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 -o Acquire::https::Timeout=12 install -y --no-install-recommends gcc libc6-dev libx11-dev libxext-dev libxtst-dev libxfixes-dev libjpeg62-turbo-dev
FROM sdk AS compile
COPY transport.c /build/transport.c
RUN gcc -O3 -Wall -Wextra -Werror /build/transport.c -o /build/wxpipe -lX11 -lXext -lXtst -lXfixes -ljpeg
FROM scratch AS bridge
COPY --from=compile /build/wxpipe /wxpipe
FROM desktop AS client
RUN --mount=type=bind,source=wechat.deb,target=/tmp/wechat.deb \
    echo 'd5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b  /tmp/wechat.deb' | sha256sum -c - && \
    dpkg -i /tmp/wechat.deb && test -x /opt/wechat/wechat
FROM client
COPY --from=compile /build/wxpipe /usr/local/bin/wxpipe-5.0
RUN ln -s wxpipe-5.0 /usr/local/bin/wxpipe
COPY --chmod=0755 launch.sh /usr/local/bin/launch
ENV DISPLAY=:78 HOME=/home/wechat XDG_RUNTIME_DIR=/tmp/wx-runtime LIBGL_ALWAYS_SOFTWARE=1
USER 1101:1101
WORKDIR /home/wechat
ENTRYPOINT ["/usr/local/bin/launch"]
