FROM ubuntu:24.04

LABEL org.opencontainers.image.title="AirPrint Server"
LABEL org.opencontainers.image.description="AirPrint bridge for Canon MF8350CDN network printer"
LABEL org.opencontainers.image.source="https://github.com/arionl/airprint-server"

ENV DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# Packages: CUPS 2.4.7+ (includes PPD InputSlot → media-col-default fix,
# OpenPrinting/cups issue #238) + Avahi + D-Bus + Canon driver dependencies
# ---------------------------------------------------------------------------
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        cups \
        cups-client \
        cups-bsd \
        cups-filters \
        cups-pdf \
        avahi-daemon \
        avahi-utils \
        libnss-mdns \
        dbus \
        ghostscript \
        python3 \
        iproute2 \
        procps \
        libxml2 \
        libgtk-3-0 \
        libjbig0 \
        libgcrypt20 \
        lsb-release \
    && apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Canon UFR II / UFRII LT driver (v6.30)
# ---------------------------------------------------------------------------
# Single .deb for amd64 — bundles common + driver modules.
# If no tarball is present, the build continues without the Canon driver
# (CUPS falls back to driverless IPP Everywhere mode).
COPY drivers/ /tmp/canon-drivers/

RUN if ls /tmp/canon-drivers/*.tar.gz 1>/dev/null 2>&1; then \
        cd /tmp/canon-drivers && \
        tar xzf *.tar.gz && \
        ARCH_DIR="$(dpkg --print-architecture)" && \
        case "$ARCH_DIR" in \
            amd64) DRIVER_SUBDIR="x64" ;; \
            arm64) DRIVER_SUBDIR="ARM64" ;; \
            i386)  DRIVER_SUBDIR="x86" ;; \
            *)     DRIVER_SUBDIR="$ARCH_DIR" ;; \
        esac && \
        DEB=$(find . -name '*_'"$ARCH_DIR"'.deb' -path "*/$DRIVER_SUBDIR/*" | head -1) && \
        if [ -z "$DEB" ]; then \
            DEB=$(find . -name '*_'"$ARCH_DIR"'.deb' | head -1) ; \
        fi && \
        if [ -n "$DEB" ]; then \
            echo "Installing Canon UFR II driver ($ARCH_DIR): $DEB" && \
            apt-get update && \
            apt-get install -y --no-install-recommends -f "$PWD/$DEB" && \
            apt-get clean && \
            rm -rf /var/lib/apt/lists/* /tmp/canon-drivers; \
        else \
            echo "WARNING: No $ARCH_DIR .deb found in driver tarball" && \
            rm -rf /tmp/canon-drivers; \
        fi \
    else \
        echo "WARNING: No Canon driver tarball in drivers/ — building without Canon driver"; \
    fi

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
COPY config/cupsd.conf /etc/cups/cupsd.conf
COPY config/avahi-daemon.conf /etc/avahi/avahi-daemon.conf

# Ensure runtime directories exist
RUN mkdir -p /var/run/dbus /var/run/avahi-daemon /var/spool/cups-pdf

# ---------------------------------------------------------------------------
# Scripts
# ---------------------------------------------------------------------------
COPY scripts/entrypoint.sh /entrypoint.sh
COPY scripts/configure-printer.sh /configure-printer.sh
RUN chmod +x /entrypoint.sh /configure-printer.sh

# ---------------------------------------------------------------------------
# Volumes: persist CUPS config across container restarts
# ---------------------------------------------------------------------------
VOLUME ["/etc/cups", "/var/log/cups"]

EXPOSE 631 5353/udp

ENTRYPOINT ["/entrypoint.sh"]
