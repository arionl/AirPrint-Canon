# AirPrint Server

A Docker container that bridges a network printer into Apple AirPrint,
allowing iOS devices (iPhone, iPad) to print without installing any
drivers or apps.

Built for a **Canon MF8350CDN** network color laser printer, but works
with any network printer that CUPS supports.

## How It Works

```
iPhone/iPad ──(AirPrint/mDNS)──> [Docker Container] ──(socket/lpd/ipp)──> Printer
                 port 631 IPP         CUPS + Avahi          port 9100
                 port 5353 mDNS                              (Canon MF8350CDN)
```

The container runs three services:

1. **CUPS** — the print server. Accepts jobs from iOS via IPP, converts
   them to the printer's native format via the Canon UFR II driver (or
   driverless IPP Everywhere), and sends them to the printer.
2. **Avahi** — mDNS/Bonjour advertiser. Broadcasts the printer on the
   network so iOS devices discover it automatically in the Print dialog.
3. **D-Bus** — IPC between CUPS and Avahi.

## Quick Start

```bash
# 1. Copy the env template and set your printer's IP
cp .env.example .env
# Edit .env: set PRINTER_IP to your Canon's LAN address

# 2. (Optional) Download the Canon UFR II driver
#    Place the .tar.gz in the drivers/ directory
#    Without it, CUPS uses driverless mode (may work for your printer)

# 3. Build and start
docker compose up -d --build

# 4. Verify it's running
docker logs airprint-server

# 5. On your iPhone, open any app → Share → Print
#    The printer should appear automatically
```

## Configuration

All configuration is via environment variables in `docker-compose.yml`
or the `.env` file:

| Variable | Default | Description |
|----------|---------|-------------|
| `PRINTER_IP` | *(required)* | LAN IP address or hostname of the printer |
| `PRINTER_DISPLAY_NAME` | `Canon MF8350CDN (Office AirPrint)` | Name shown in the iOS Print dialog |
| `PRINTER_NAME` | `Canon_MF8350CDN` | Internal CUPS queue name (not shown to users) |
| `PRINTER_PROTOCOL` | `socket` | Connection protocol: `socket`, `lpd`, or `ipp` |
| `CUPS_ADMIN_PASSWORD` | `printadmin` | Password for CUPS web admin (user: `admin`) |
| `AVAHI_HOSTNAME` | `airprint-server` | mDNS hostname (`.local` is appended) |

### Connection Protocols

| Protocol | URI Format | Port | Notes |
|----------|------------|------|-------|
| `socket` | `socket://<IP>:9100` | 9100 | Raw HP JetDirect protocol. Fastest, most compatible. |
| `lpd` | `lpd://<IP>/lp` | 515 | Line Printer Daemon. Older but reliable. |
| `ipp` | `ipp://<IP>/ipp/print` | 631 | Internet Printing Protocol. Requires IPP support. |

## CUPS Web Admin

The CUPS web interface is available at `http://<host>:631`.

- **User:** `admin`
- **Password:** value of `CUPS_ADMIN_PASSWORD` (default: `printadmin`)

From here you can:
- Add/remove/modify printers
- Print test pages
- View print jobs and error logs
- Change default paper size, duplex settings, etc.

## Canon UFR II Driver

The Canon MF8350CDN uses Canon's proprietary UFR II (Ultra Fast
Rendering II) print language — it does not speak PostScript or IPP
Everywhere natively. The official Canon UFR II Linux driver is required
for best print quality.

### Installing the driver

1. Download the UFR II / UFRII LT driver from
   [Canon's support site](https://www.usa.canon.com/support/help-center/download-driver)
   (search for "imageCLASS" → "Linux driver")
2. Place the `.tar.gz` file in the `drivers/` directory
3. Rebuild: `docker compose up -d --build`

The Dockerfile will automatically extract and install the `.deb`
packages for amd64.

**Without the driver**, CUPS falls back to driverless IPP Everywhere
mode (`-m everywhere`), which may or may not produce correct output on
the Canon MF8350CDN.

## Networking

This container **requires host networking** (`network_mode: host`) for
mDNS/Bonjour discovery to work. Docker's default bridge network blocks
multicast, which iOS needs to discover AirPrint printers.

### Avahi interface

The file `config/avahi-daemon.conf` restricts mDNS broadcasts to a single
interface via `allow-interfaces`. The default is `eth0`, but you should
update this to match the primary network interface on your Docker host:

```bash
# Find your primary interface
ip -brief addr show

# Edit config/avahi-daemon.conf and set allow-interfaces accordingly
# Common values: eth0, ens18, enp3s0, wlan0
```

If your Docker host already runs Avahi or another mDNS service, you may
need to stop it to avoid port 5353 conflicts:

```bash
sudo systemctl stop avahi-daemon
```

## Troubleshooting

### Printer not showing up on iOS

1. Verify the container is running: `docker ps`
2. Check logs: `docker logs airprint-server`
3. Test mDNS from another machine:
   ```bash
   avahi-browse -rt _ipp._tcp
   ```
4. Ensure the Docker host and iOS device are on the same network/VLAN
5. If on different VLANs, mDNS won't cross subnet boundaries — consider
   an mDNS reflector or Avahi's `enable-reflector=yes`

### Jobs sent but nothing prints

1. Check the CUPS web UI at `http://<host>:631` → Printers → select
   printer → "Show All Jobs"
2. Verify the printer IP is correct: `lpstat -v`
3. Test connectivity: `nc -zv <PRINTER_IP> 9100` (for socket protocol)
4. Check if the Canon UFR II driver is installed: `lpinfo -m | grep -i canon`
5. Look for filter errors in CUPS logs: check "Logs" in the web UI

### iOS asks for username/password

This means the anonymous print policy isn't applied. The entrypoint
script patches this automatically, but if it fails:

1. Open `http://<host>:631/admin`
2. Go to Administration → Edit Configuration File
3. Ensure the `<Policy default>` section allows anonymous `Send-Document`

## Service Management

```bash
# Start / stop / restart
docker compose up -d
docker compose down
docker compose restart

# View logs
docker logs -f airprint-server

# Rebuild after config changes
docker compose up -d --build
```

## Project Structure

```
airprint-server/
├── Dockerfile              Debian + CUPS + Avahi + D-Bus + Canon driver
├── docker-compose.yml      Host networking, env config, volume
├── .env.example            Template for environment variables
├── config/
│   ├── cupsd.conf          CUPS server config (listen, auth, policies)
│   └── avahi-daemon.conf   mDNS config
├── scripts/
│   ├── entrypoint.sh       Startup: dbus → avahi → cups → configure
│   └── configure-printer.sh  lpadmin setup + Avahi service file
├── drivers/                Canon UFR II .tar.gz goes here
└── README.md
```

## License

Provided as-is for personal use.
