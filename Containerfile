# HPLIP version to build. Update the version and the checksum together.
ARG HPLIP_VERSION=3.26.10

FROM quay.io/fedora/fedora:45 AS hplip
ARG HPLIP_VERSION
ARG HPLIP_SHA256=55ddf24e22d3050bbbfd95ffd797c20f83d6e962bb40157b3e07a35d9e5eec45
# OpenPrinting's HPLIP patches and source preparation
ARG LEGACY_DRIVERS_COMMIT=7651efba0c05548d0d8519a509f0b94da33a771d

RUN dnf install -y \
    autoconf \
    automake \
    avahi-devel \
    cups-devel \
    curl \
    dbus-devel \
    findutils \
    gawk \
    gcc \
    gcc-c++ \
    git \
    gzip \
    libjpeg-turbo-devel \
    libtool \
    libusb1-devel \
    make \
    net-snmp-devel \
    openssl-devel \
    patch \
    perl-interpreter \
    pkgconf-pkg-config \
    python3-devel \
    tar \
    which \
    && dnf clean all

WORKDIR /build
COPY patches/hplip-plugin-*-oci.patch /build/patches/

# prepare-source.sh removes HP's proprietary binaries and applies the
# distribution patches. Our own patches only change where the plugin is stored.
RUN curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o hplip.tar.gz \
        "https://downloads.sourceforge.net/project/hplip/hplip/${HPLIP_VERSION}/hplip-${HPLIP_VERSION}.tar.gz" \
    && echo "${HPLIP_SHA256}  hplip.tar.gz" | sha256sum -c - \
    && mkdir hplip \
    && tar xzf hplip.tar.gz -C hplip --strip-components=1 \
    && git init -q legacy-drivers \
    && git -C legacy-drivers fetch -q --depth 1 \
        https://github.com/OpenPrinting/legacy-drivers.git "$LEGACY_DRIVERS_COMMIT" \
    && git -C legacy-drivers checkout -q --detach FETCH_HEAD \
    && test "$(git -C legacy-drivers rev-parse HEAD)" = "$LEGACY_DRIVERS_COMMIT" \
    && legacy-drivers/hplip/prepare-source.sh hplip \
    && for file in patches/*.patch; do \
        patch -d hplip -p1 -f --no-backup-if-mismatch < "$file" || exit 1; \
    done

# Printing only: no scanning, fax or GUI
RUN cd hplip \
    && touch NEWS README AUTHORS ChangeLog INSTALL \
    && autoreconf --force --install \
    && ./configure \
        --prefix=/usr \
        --libdir=/usr/lib64 \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --with-hpppddir=/usr/share/ppd/hplip/HP \
        --without-docdir \
        --without-htmldir \
        --without-drvdir \
        --without-icondir \
        --enable-hpcups-install \
        --enable-cups-ppd-install \
        --enable-network-build \
        --disable-cups-drv-install \
        --disable-hpijs-install \
        --disable-foomatic-rip-hplip-install \
        --disable-foomatic-drv-install \
        --disable-foomatic-ppd-install \
        --disable-imageProcessor-build \
        --disable-class-driver \
        --disable-scan-build \
        --disable-gui-build \
        --disable-fax-build \
        --disable-qt3 \
        --disable-qt4 \
        --disable-qt5 \
        PYTHON=python3 \
    && find . -name '*.ppd' -exec gzip -nf {} + \
    && find data -regextype posix-extended -regex '.*\.(ldl|pcl|ps|pdf)' -exec gzip -nf {} + \
    && make -j"$(nproc)" \
    && make install DESTDIR=/rootfs \
    && find /rootfs -name '*.la' -delete

# "make install" leaves out the PostScript PPDs. Also remove "(recommended)",
# as HPLIP is the only driver here, and empty the "%%" option codes (issue #17).
# HPLIP's scripts call "python", which Fedora does not provide by default.
RUN ppd_dir=/rootfs/usr/share/ppd/hplip/HP \
    && install -m 0644 hplip/prnt/ps/*.ppd.gz "$ppd_dir/" \
    && gunzip -f "$ppd_dir"/*.gz \
    && perl -pi -e 's/(\*NickName:.*\S+)\s*\(recommended\)/$1/; s/^(\*\w+ [^:]+:\s*)"%%"(\s*)$/$1""$2/' "$ppd_dir"/*.ppd \
    && find /rootfs/usr/share/hplip -name '*.py' -exec sed -i '1s|^#!.*python.*|#!/usr/bin/python3|' {} + \
    && install -Dm 0644 hplip/COPYING /rootfs/usr/share/licenses/hplip-printer-app-hplip/COPYING


FROM quay.io/fedora/fedora:45 AS builder
ARG HPLIP_VERSION

RUN dnf install -y 'dnf-command(builddep)' \
    && dnf --enablerepo=\*source* builddep -y libcupsfilters libppd \
    && dnf install -y \
    autoconf \
    automake \
    avahi-devel \
    cups-devel \
    gcc \
    gcc-c++ \
    gettext-devel \
    git \
    gnutls-devel \
    libcurl-devel \
    libexif-devel \
    libjpeg-turbo-devel \
    libjxl-devel \
    libpng-devel \
    libtiff-devel \
    libtool \
    libusb1-devel \
    make \
    openssl-devel \
    pam-devel \
    perl-interpreter \
    pkgconf-pkg-config \
    poppler-devel \
    qpdf-devel \
    which \
    zlib-devel \
    && dnf clean all

WORKDIR /build

RUN git clone --depth 1 --recurse-submodules https://github.com/OpenPrinting/libcups.git \
    && cd libcups \
    && ./configure --prefix=/usr --libdir=/usr/lib64 \
    && make -j"$(nproc)" \
    && make install

# Same PAPPL revision as the PostScript Printer Application
RUN pappl_revision=48463f7b8c2d78cf812a8ae27c34e76d3c4a6753 \
    && git init pappl \
    && cd pappl \
    && git fetch --depth 1 https://github.com/michaelrsweet/pappl.git "$pappl_revision" \
    && git checkout --detach FETCH_HEAD \
    && test "$(git rev-parse HEAD)" = "$pappl_revision" \
    && ./configure --prefix=/usr --libdir=/usr/lib64 --enable-libusb --with-dnssd=avahi \
    && make -j"$(nproc)" \
    && make install

RUN git clone --depth 1 --recurse-submodules https://github.com/michaelrsweet/pdfio.git \
    && cd pdfio \
    && ./configure --prefix=/usr --libdir=/usr/lib64 \
    && make -j"$(nproc)" \
    && make install

RUN git clone --depth 1 https://github.com/OpenPrinting/libcupsfilters.git \
    && cd libcupsfilters \
    && ./autogen.sh \
    && ./configure --prefix=/usr --libdir=/usr/lib64 --disable-mutool \
    && make -j"$(nproc)" \
    && make install

RUN git clone --depth 1 https://github.com/OpenPrinting/libppd.git \
    && cd libppd \
    && ./autogen.sh \
    && ./configure --prefix=/usr --libdir=/usr/lib64 --disable-mutool \
    && make -j"$(nproc)" \
    && make install

RUN git clone --depth 1 https://github.com/OpenPrinting/pappl-retrofit.git \
    && cd pappl-retrofit \
    && ./autogen.sh \
    && ./configure --prefix=/usr --libdir=/usr/lib64 \
    && make -j"$(nproc)" \
    && make install

COPY . /build/hplip-printer-app
WORKDIR /build/hplip-printer-app
# SNAP=1 selects the plugin handling for read-only, packaged installations.
# The Makefile expects a version number with four parts.
RUN set -- \
        VERSION="${HPLIP_VERSION}-1" \
        HPLIP_CONF_DIR=/etc/hp \
        HPLIP_PLUGIN_STATE_DIR=/var/lib/hp \
        HPLIP_PLUGIN_ALT_DIR=/var/lib/hplip-printer-app \
        SNAP=1 \
    && mkdir -p /usr/lib/cups \
    && make clean \
    && make -j"$(nproc)" "$@" \
    && make install "$@" DESTDIR=/rootfs


FROM quay.io/fedora/fedora-minimal:45

# Leave out recommended packages, which would pull in graphics drivers and
# video codecs and more than double the image size.
RUN microdnf install -y --nodocs --setopt=install_weak_deps=0 \
    avahi-libs \
    avahi-tools \
    ca-certificates \
    cups \
    cups-filters \
    cups-libs \
    dbus-libs \
    dejavu-sans-mono-fonts \
    ghostscript \
    gnupg2 \
    gnutls \
    libcurl \
    libexif \
    libjpeg-turbo \
    libjxl \
    libpng \
    libtiff \
    libusb1 \
    net-snmp-libs \
    openssl-libs \
    perl-interpreter \
    poppler \
    python3 \
    python3-dbus \
    qpdf-libs \
    shadow-utils \
    which \
    && microdnf clean all

COPY --from=builder /usr/lib64/libcups3*.so* /usr/lib64/
COPY --from=builder /usr/lib64/libpappl*.so* /usr/lib64/
COPY --from=builder /usr/lib64/libpdfio*.so* /usr/lib64/
COPY --from=builder /usr/lib64/libcupsfilters*.so* /usr/lib64/
COPY --from=builder /usr/lib64/libppd*.so* /usr/lib64/
COPY --from=hplip /rootfs/ /
COPY --from=builder /rootfs/ /
COPY --from=builder /usr/share/legacy-printer-app/testpage.pdf /usr/share/hplip-printer-app/testpage.pdf

# Stop the build if a library is missing or HPLIP's tools do not start
RUN ldconfig \
    && mkdir /tmp/check \
    && for file in /usr/bin/hplip-printer-app /usr/lib/cups/backend/hp \
        /usr/lib/cups/filter/hpcups /usr/lib/cups/filter/hpps; do \
        if ldd "$file" | grep "not found"; then \
            echo "missing libraries for $file" >&2; \
            exit 1; \
        fi; \
    done \
    && HOME=/tmp/check hp-probe -h > /dev/null \
    && rm -rf /tmp/check

# HPLIP keeps its plugin state in /var/lib/hp. Point that into the app's
# state directory, so that a single volume holds everything.
RUN useradd -r -u 1001 -g lp -d /var/run/hplip-printer-app -s /sbin/nologin printer-app \
    && mkdir -p /var/run/hplip-printer-app /var/spool/hplip-printer-app \
        /var/lib/hplip-printer-app/hp \
        /var/lib/hplip-printer-app/plugin \
        /var/lib/hplip-printer-app/ppd \
    && rm -rf /var/lib/hp \
    && ln -s hplip-printer-app/hp /var/lib/hp \
    && chown -R 1001:lp /var/run/hplip-printer-app /var/spool/hplip-printer-app /var/lib/hplip-printer-app \
    && find /var/run/hplip-printer-app /var/spool/hplip-printer-app /var/lib/hplip-printer-app \
        -type d -exec chmod 2775 {} +

# Some CUPS backends, and HPLIP's "hp" backend, are only executable by root.
# Give the app's group access to its own copies.
ENV BACKEND_DIR=/usr/libexec/hplip-printer-app/backend
RUN install -d -m 0755 "$BACKEND_DIR" \
    && cp -a /usr/lib/cups/backend/. "$BACKEND_DIR/" \
    && for backend in hp ipp lpd usb; do \
        chgrp lp "$BACKEND_DIR/$backend" \
            && chmod g+rx "$BACKEND_DIR/$backend" \
            || exit 1; \
    done

# HPLIP's tools write their settings to the home directory
ENV HOME=/var/run/hplip-printer-app
USER 1001:lp
WORKDIR /var/run/hplip-printer-app

EXPOSE 8000

ENTRYPOINT ["/usr/bin/hplip-printer-app"]
CMD ["-o", "server-port=8000", "server"]
