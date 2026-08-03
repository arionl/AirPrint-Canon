#!/bin/bash
# ===========================================================================
# entrypoint.sh — Orchestrate startup of the AirPrint server container.
#
# Starts services in order:
#   1. D-Bus system bus
#   2. Avahi daemon (mDNS/Bonjour)
#   3. CUPS daemon (IPP print server)
#   4. configure-printer.sh (if printer not yet configured)
#
# Then waits for SIGTERM/SIGINT and shuts everything down cleanly.
# ===========================================================================
set -euo pipefail

log() { echo "[entrypoint] $*"; }

# ── Defaults ──
export AVAHI_HOSTNAME="${AVAHI_HOSTNAME:-airprint-server}"
export PRINTER_NAME="${PRINTER_NAME:-Canon_MF8350CDN}"
export PRINTER_PROTOCOL="${PRINTER_PROTOCOL:-socket}"

# ── Set the hostname for Avahi/mDNS ──
hostname "$AVAHI_HOSTNAME" 2>/dev/null || true
echo "$AVAHI_HOSTNAME" > /etc/hostname 2>/dev/null || true

# ── Trap signals for clean shutdown ──
shutdown() {
    log "Shutting down..."
    killall cupsd 2>/dev/null || true
    avahi-daemon -k 2>/dev/null || true
    killall dbus-daemon 2>/dev/null || true
    # Clean up pid files so next start is clean
    rm -f /var/run/dbus/pid /var/run/dbus/system_bus_socket /var/run/avahi-daemon/pid
    log "Stopped."
    exit 0
}
trap shutdown SIGTERM SIGINT

# ── 1. Start D-Bus ──
log "Starting D-Bus system bus..."
mkdir -p /var/run/dbus
# Clean up stale pid/socket from previous container instance
rm -f /var/run/dbus/pid /var/run/dbus/system_bus_socket
dbus-daemon --system --fork
sleep 2
if pgrep dbus-daemon >/dev/null 2>&1; then
    log "D-Bus started."
else
    log "ERROR: D-Bus failed to start!"
    exit 1
fi

# ── 2. Start Avahi ──
log "Starting Avahi daemon..."
mkdir -p /var/run/avahi-daemon
# Clean up stale pid from previous container instance
rm -f /var/run/avahi-daemon/pid
avahi-daemon -D
sleep 2
if pgrep avahi-daemon >/dev/null 2>&1; then
    log "Avahi started."
else
    log "ERROR: Avahi failed to start!"
    exit 1
fi

# ── 3. Start CUPS ──
log "Starting CUPS daemon..."

# Remove stale socket from previous container instance
rm -f /run/cups/cups.sock
cupsd -f &
CUPSD_PID=$!
sleep 2

# Wait for CUPS to accept connections
for i in $(seq 1 15); do
    if lpstat -r >/dev/null 2>&1; then
        log "CUPS started (PID $CUPSD_PID)."
        break
    fi
    if [ $i -eq 15 ]; then
        log "ERROR: CUPS failed to become ready!"
        exit 1
    fi
    sleep 1
done

# ── 4. Configure printer (idempotent) ──
if [ -n "${PRINTER_IP:-}" ]; then
    log "Configuring printer (PRINTER_IP=${PRINTER_IP})..."
    /configure-printer.sh || log "WARNING: Printer configuration had errors."
else
    log "No PRINTER_IP set — skipping printer configuration."
    log "Set PRINTER_IP env var or configure manually via http://$(hostname):631"
fi

# ── Ready ──
log "============================================"
log " AirPrint Server is running!"
log "   Web UI:  http://$(hostname):631"
log "   Printer: ${PRINTER_NAME}"
log "   Host:    ${AVAHI_HOSTNAME}.local"
log "============================================"

# ── Wait for the CUPS process ──
wait "$CUPSD_PID"
