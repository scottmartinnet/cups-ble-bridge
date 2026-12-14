# CUPS BLE Bridge

**Print to a Bluetooth LE (BLE) label or receipt printer from any Mac app, as a normal macOS printer.**

Many thermal label and receipt printers connect by USB or Bluetooth Low Energy. On a Mac, their driver only
works over USB: the printer doesn't show up in System Settings → Printers & Scanners over Bluetooth, and only
the maker's own app or Chrome extension can print to it wirelessly. CUPS BLE Bridge adds a printer to your Mac
that uses the printer's own Mac driver (its CUPS PPD) and sends the jobs over Bluetooth LE instead. It then
appears in every print dialog, and works with `lp` and anything else that prints through CUPS.

Tested with a Rongta RP425 4x6 shipping label printer (ZPL, 203 dpi) on macOS 15. Needs macOS 13 or later. Free
and open source (MIT).

## Will it work with my printer?

It needs both of these:

- **A Mac driver for the printer, already set up on your Mac**, e.g. by connecting it once over USB. The app
  copies that printer's driver and settings.
- **A printer whose Bluetooth LE takes the same print data as its USB port.** Many label and receipt printers
  built on common Bluetooth modules do. Printers that use a protocol of their own over Bluetooth (many small
  "cat" and sticker printers) don't, and need a dedicated driver instead.

When you add a printer, the app connects to it and shows how it would send jobs; printing a test page tells you
whether the printer understands them.

## Install

1. Download `CUPS-BLE-Bridge-<version>.dmg` from the releases, open it, and drag **CUPS BLE Bridge** to
   Applications.
2. Open it. This release isn't signed by an identified developer, so macOS refuses the first time: go to
   System Settings → Privacy & Security, find the message about CUPS BLE Bridge, click **Open Anyway**, and
   confirm.
3. Set the printer up over USB first if you haven't (System Settings → Printers & Scanners), then unplug it if
   you like.

## Add a printer

1. Turn the printer on, and close its maker's app or browser extension: a Bluetooth LE printer only shows while
   nothing else is connected to it.
2. In CUPS BLE Bridge, click **Add Printer…**. Allow Bluetooth when macOS asks.
3. **Printer**: choose it. Only devices advertising a printer service are listed; if yours isn't, turn on
   **Show all Bluetooth devices**.
4. **Connection**: the app connects and shows how it will send jobs. An error here means it couldn't reach the
   printer or found nowhere to send data.
5. **Driver**: choose the same printer as it's already set up on this Mac (its USB queue).
6. Click **Add Printer** and enter your password: adding a printer to macOS needs an administrator.
7. If macOS asks, turn CUPS BLE Bridge on in System Settings → General → Login Items: that's its background
   service, which sends the jobs.
8. Click **Print Test Page** (a generic page, which may print shrunk on a label), or print anything from any app
   to the new printer, named after the printer's Bluetooth name with "(Bluetooth)".

## How it works

```
app ──▶ the Bluetooth printer's queue ──▶ the printer's own driver ──▶ localhost
                                                                          │
              the app's background service (started by macOS for each job)
                                                                          │
                                                Bluetooth LE ──▶ printer
```

- The printer the app adds is an ordinary CUPS print queue. It runs the printer's own driver, exactly as its USB
  queue does, and hands the result to CUPS's standard network backend, pointed at a port on this Mac.
- The app registers a background service (a launchd agent) that listens on those ports. macOS starts it when a
  job arrives; it finds the printer by its Bluetooth name, connects, sends the job, disconnects, and quits once
  idle. Nothing runs between jobs, and the printer is free for other apps between jobs.
- Why not a plain printer driver? macOS doesn't allow Bluetooth to the part of the print system that talks to
  printers (CUPS backends run outside your login session). The background service runs in your session, where
  it can be allowed.

## Troubleshooting

**Show Log** in the app opens the background service's log (`~/Library/Logs/cups-ble-bridge.log`).

- **"wasn't found or didn't connect"**: the printer is off, out of range, or connected to another app.
- **"Not allowed to use Bluetooth"**: allow CUPS BLE Bridge in System Settings → Privacy & Security →
  Bluetooth.
- **The print queue says the job printed, but nothing came out**: the print system only sees the job reach the
  background service, not the Bluetooth part. Check the log.

## Uninstall

In CUPS BLE Bridge, **Remove** each printer (this removes its print queue, and the background service with the
last one), then move the app to the Trash. Deleting the app first leaves its print queues behind; remove them in
System Settings → Printers & Scanners.

## Limits

- Bluetooth errors don't reach the print system: a job can show as printed when it wasn't (see the log).
- Jobs are paced by Bluetooth acknowledgements, not by the printer's own flow control, which some printers have.
  Very large jobs could overrun a slow printer's buffer.
- Up to 8 Bluetooth printers.
- It relies on PPD printer drivers, which CUPS has deprecated. When macOS stops supporting them, this stops along
  with the printer's USB queue.

## Common questions

**My printer has Bluetooth, but my Mac can't print to it. Why?**
Printers that use Bluetooth Low Energy (BLE) don't appear in Printers & Scanners: macOS only adds classic
Bluetooth printers there, and the printer's Mac driver only knows USB (or the network). Over BLE, only the
maker's own app, phone app or Chrome extension can reach it. This app connects the driver to the printer over
BLE.

**Can I print without the maker's Chrome extension or app?**
Yes, if the printer has a Mac driver. Chrome extensions that provide printers (`chrome.printerProvider`) only
work in Chrome's print dialog: other apps can't use them, and on a Mac other extensions can't print to them
either. With this app, the printer is an ordinary Mac printer that every app can use, including Chrome,
scripts (`lp`) and web apps that print through the system.

**Which printers does it work with?**
Printers that have a Mac driver and accept the same print data over Bluetooth LE as over USB: common for
thermal label and receipt printers that speak ZPL, TSPL, EPL or ESC/POS through a standard BLE module. Tested
with a Rongta RP425. Printers that use a protocol of their own over Bluetooth (many small "cat" and sticker
printers) and printers with no Mac driver won't work.

**Why not just a CUPS printer driver or backend?**
That was the first attempt. macOS won't let CUPS backends use Bluetooth: CoreBluetooth reports them as
unauthorized, whether they run as `_lp` or as root, because they run outside the user's login session. So the
Bluetooth part runs as a launchd agent in your session, which CUPS reaches through its standard `socket://`
backend on localhost.

**Does it run all the time?**
No. macOS starts the background service when a job arrives, and it quits once idle. It connects to the printer
only while sending a job.

## Advanced

The app keeps its printers in `~/Library/Application Support/cups-ble-bridge/printers.json`. A printer's
`options` can set where and how jobs are written, in the form `service=FF00&characteristic=FF02&chunk=100&timeout=20`:

| Option | Default | |
|---|---|---|
| `service`, `characteristic` | chosen | Where to write. By default, the first of the common printer-module pairs the printer has (`FF00`/`FF02`, `18F0`/`2AF1`, Microchip's `49535343-…`, `E7810A71-…`), else its first writable characteristic. |
| `chunk` | `100` | Bytes per write (capped at what the connection allows) |
| `timeout` | `20` | Seconds to find and connect to the printer |

The background service's program also works from Terminal:

```sh
B="/Applications/CUPS BLE Bridge.app/Contents/MacOS/cups-ble-bridge"
"$B"                                  # Bluetooth LE devices in range
"$B" probe "ble://RP425-XXXX-BLE"     # how it would write to that printer, sending nothing
printf '^XA^FO50,50^A0N,50,50^FDHello^FS^XZ' | "$B" send "ble://RP425-XXXX-BLE"   # send raw data
```

## Build

Needs the Xcode command-line tools (`xcode-select --install`).

```sh
make        # build/CUPS BLE Bridge.app, for Apple silicon and Intel
make run    # build and open it
make dmg    # build/CUPS-BLE-Bridge-<version>.dmg
```

- `Sources/App`: the app (SwiftUI): adding and removing printers, registering the background service.
- `Sources/Bridge`: the background service's program.
- `Sources/Shared`: Bluetooth LE (finding printers, sending jobs) and the printer list.
- `Resources`: the Info.plists and the background service's launchd definition.

## License

MIT: see [LICENSE](LICENSE).
