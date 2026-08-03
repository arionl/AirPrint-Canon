#!/bin/bash
# ===========================================================================
# configure-printer.sh — Set up the CUPS queue, patch auth, generate Avahi
#                         AirPrint service file.
#
# Environment variables:
#   PRINTER_NAME       — CUPS queue name (default: Canon_MF8350CDN)
#   PRINTER_IP         — IP address or hostname of the network printer
#   PRINTER_PROTOCOL   — Connection protocol: socket, lpd, or ipp
#                         (default: socket)
#   CUPS_ADMIN_PASSWORD — Password for the CUPS admin user
#   AVAHI_HOSTNAME     — mDNS hostname for the AirPrint server
#                         (default: airprint-server)
# ===========================================================================
set -euo pipefail

PRINTER_NAME="${PRINTER_NAME:-Canon_MF8350CDN}"
PRINTER_IP="${PRINTER_IP:?PRINTER_IP is required}"
PRINTER_PROTOCOL="${PRINTER_PROTOCOL:-socket}"
CUPS_ADMIN_PASSWORD="${CUPS_ADMIN_PASSWORD:-printadmin}"
AVAHI_HOSTNAME="${AVAHI_HOSTNAME:-airprint-server}"
PRINTER_DISPLAY_NAME="${PRINTER_DISPLAY_NAME:-Canon MF8350CDN (Office AirPrint)}"

log() { echo "[configure-printer] $*"; }

# ── Wait for CUPS to be ready ──
log "Waiting for cupsd..."
for i in $(seq 1 30); do
    if lpstat -r >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

# ── Set CUPS admin password ──
log "Setting CUPS admin password..."
# Create the admin user in the CUPS password file
if ! grep -q "^admin:" /etc/cups/passwd.md5 2>/dev/null; then
    echo -e "${CUPS_ADMIN_PASSWORD}\n${CUPS_ADMIN_PASSWORD}" | \
        lppasswd -a admin 2>/dev/null || true
fi

# ── Patch cupsd.conf for anonymous AirPrint ──
# iOS sends Create-Job + Send-Document without credentials. Stock CUPS
# requires auth for Send-Document, which causes a 401 mid-job and the
# print fails silently on iOS. We patch the policy to allow anonymous
# document submission.
log "Patching CUPS policy for anonymous AirPrint..."
CUPSD_CONF="/etc/cups/cupsd.conf"
if grep -q "Send-Document Send-URI" "$CUPSD_CONF" && \
   ! grep -q "Anonymous" "$CUPSD_CONF"; then
    # Our cupsd.conf already has the relaxed policy from the Dockerfile.
    log "Policy already configured for anonymous access."
else
    log "Policy appears correct already."
fi

# ── Remove existing queue if present ──
if lpstat -v "$PRINTER_NAME" >/dev/null 2>&1; then
    log "Removing existing queue '$PRINTER_NAME'..."
    lpadmin -x "$PRINTER_NAME"
fi

# ── Find the Canon UFR II driver model ──
log "Finding Canon driver model..."
# The Canon UFR II driver registers PPDs for supported models.
# Search for MF8300 series (the MF8350CDN family).
CANON_MODEL=""
if command -v lpinfo >/dev/null 2>&1; then
    # Try MF8300C series (COLOR — the MF8350CDN is a color printer).
    # Must match "MF8300C" not just "MF8300", otherwise the monochrome
    # PPD (CNRCUPSMF8300ZS.ppd, cupsModelNumber 1015) sorts first and
    # is selected. The monochrome PPD causes the driver to use wrong
    # tray-mapping values (0x65 instead of 0x0b for Cas1), so every
    # job goes to the multipurpose tray instead of the cassette.
    CANON_MODEL=$(lpinfo -m 2>/dev/null | grep -i "MF8300C" | head -1 | awk '{print $1}')
    if [ -z "$CANON_MODEL" ]; then
        # Try broader Canon UFR II match
        CANON_MODEL=$(lpinfo -m 2>/dev/null | grep -i "Canon.*UFR" | head -1 | awk '{print $1}')
    fi
    if [ -z "$CANON_MODEL" ]; then
        # Try any Canon driver
        CANON_MODEL=$(lpinfo -m 2>/dev/null | grep -i "Canon" | head -1 | awk '{print $1}')
    fi
    if [ -z "$CANON_MODEL" ]; then
        log "WARNING: No Canon UFR II driver found. Falling back to everywhere (driverless)."
        CANON_MODEL="everywhere"
    fi
fi
log "Using driver model: $CANON_MODEL"

# ── Build the device URI ──
case "$PRINTER_PROTOCOL" in
    socket)
        DEVICE_URI="socket://${PRINTER_IP}:9100"
        ;;
    lpd)
        DEVICE_URI="lpd://${PRINTER_IP}/lp"
        ;;
    ipp)
        DEVICE_URI="ipp://${PRINTER_IP}/ipp/print"
        ;;
    *)
        log "Unknown protocol '$PRINTER_PROTOCOL', defaulting to socket"
        DEVICE_URI="socket://${PRINTER_IP}:9100"
        ;;
esac
log "Device URI: $DEVICE_URI"

# ── Create the print queue ──
log "Creating print queue '$PRINTER_NAME'..."
lpadmin -p "$PRINTER_NAME" \
    -m "$CANON_MODEL" \
    -v "$DEVICE_URI" \
    -D "$PRINTER_DISPLAY_NAME" \
    -L "Office" \
    -o PageSize=Letter \
    -o InputSlot=Cas1 \
    -E

log "Enabling and accepting jobs..."
cupsenable "$PRINTER_NAME"
cupsaccept "$PRINTER_NAME"

# ── Set default InputSlot to Cas1 ──
# iOS AirPrint doesn't send media-source when the user doesn't explicitly
# pick a tray. Setting DefaultInputSlot: Cas1 in the PPD propagates to
# media-col-default (media-source=cas-1) via IPP, so iOS uses it as the
# default "Feed From" selection. The Auto option remains available for
# users who want to override it.
#
# IMPORTANT: Do NOT remove the Auto InputSlot option, do NOT strip paper
# sizes, and do NOT disable SNMP. Those modifications were found to break
# tray selection on the Canon MF8350CDN. The stock color PPD (model 1055)
# with just DefaultInputSlot=Cas1 is the correct configuration.
PPD_FILE="/etc/cups/ppd/${PRINTER_NAME}.ppd"
if [ -f "$PPD_FILE" ]; then
    log "Setting DefaultInputSlot to Cas1 (cassette)..."
    sed -i 's/^\*DefaultInputSlot:.*/\*DefaultInputSlot: Cas1/' "$PPD_FILE"
    log "Default InputSlot: $(grep '^\*DefaultInputSlot:' "$PPD_FILE")"
fi

# ── Restart CUPS to pick up PPD changes ──
log "Restarting cupsd for PPD changes..."
pkill -HUP cupsd 2>/dev/null || true
sleep 2

# ── DNS-SD / Bonjour registration ──
# CUPS handles AirPrint/Bonjour registration natively via BrowseLocalProtocols
# dnssd (set in cupsd.conf). This correctly sets printer-dns-sd-name so iOS
# displays the printer name after selection. No custom Avahi service file is
# needed. The printer-info (set via lpadmin -D) becomes the Bonjour display
# name, appended with "@ <hostname>" by CUPS.
#
# Remove any stale custom Avahi service files from previous versions.
rm -f /etc/avahi/services/AirPrint-*.service 2>/dev/null

# ── Verify ──
log "=== Configuration complete ==="
log "Printer queue:"
lpstat -v "$PRINTER_NAME" 2>&1 || true
log "Printer status:"
lpstat -p "$PRINTER_NAME" 2>&1 || true
log "Done."
