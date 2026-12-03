# IP Change

A native macOS menu bar app for switching network configurations. No Dock icon, no main window — everything lives in the menu bar.

## Features

- **Menu bar status item** showing every active network interface as `Name (hardware id)` (e.g. `Wi-Fi (en0)`). The icon is always the same `network` symbol, whatever the connection state or configuration method.
- **Per-interface submenu**: the actions first (**Change Profile**, **Scan Network…**), then, below a separator, the current IP address, subnet mask, and router — read from `SystemConfiguration` and refreshed automatically via `SCDynamicStore` notifications (no polling).
- **Network profiles**: save named configurations (DHCP or static IP + subnet + router + DNS servers) and apply them to any interface in one click.
  - Profiles are stored as JSON in `~/Library/Application Support/IPChange/profiles.json`.
  - Import/export from the **Edit Profiles** window, whose **Save** button closes it once the profile is saved (it stays open when validation rejects a field).
  - IP address, subnet mask, router, and DNS fields are validated before a profile can be saved, so a typo surfaces immediately instead of as an opaque `networksetup` failure later.
  - Applying a profile verifies the interface stayed reachable afterward (ping, falling back to an ARP lookup for gateways that block ICMP) and **automatically rolls back** to the previous configuration if not — skipped entirely for profiles with no gateway configured (e.g. point-to-point links), since there's nothing meaningful to check.
  - If an active SSH or screen-sharing session appears to be using the interface you're about to reconfigure, you're asked to confirm first.
  - **IP conflict detection**: before a static profile is applied, its address is probed on that interface (a ping bound to the interface, then an ARP lookup for devices that drop ICMP). If another device answers, you're told which one (MAC address and vendor) and offered the first free address after it on the subnet, skipping the gateway, DNS servers, and the interface's current address — or you can apply anyway, or cancel. Accepting a suggestion applies it for this time only; the saved profile is unchanged. The check only runs when the profile's address is on the subnet the interface is currently connected to, since probing any other subnet would go out through a different route and prove nothing.
- **Scan Network**: opens a window running a ping/ARP sweep of the interface's subnet — a host that ignores ICMP is still found, because a datagram sent to it forces an ARP exchange it cannot refuse, which is what turns up Windows machines whose firewall drops ping — every probe (ping, ARP lookup, port check) is bound to that interface, so two interfaces sharing a subnet never show each other's hosts — with hostname resolution from three sources — the system resolver (unicast DNS and mDNS), a NetBIOS node-status query for the Windows machines, NAS boxes and printers that register nothing in DNS, and passive Bonjour browsing for the friendly name a device publishes for itself — filling a live-updating table (IP address, hostname, MAC address, vendor, type, open ports). The vendor comes from an embedded copy of the IEEE OUI registry, so no MAC address ever leaves the machine. Each discovered host is also probed on the HTTP/HTTPS/SSH/Telnet ports the connect actions use, plus SMB, AFP, IPP, raw printing, ADB and iOS lockdown, which say what kind of device answered.
  - **Type**: what the device appears to be, in decreasing order of certainty — the hardware model it publishes in its Bonjour TXT record, spelled out as a product ("MacBook Pro", "Apple TV") rather than the board identifier Apple actually sends ("MacBookPro18,3", "AppleTV6,2"), while a printer's own model name is kept as published, the kind of device its Bonjour services imply, an open port, its MAC vendor, a NetBIOS reply, and finally the TTL of its ping reply, which starts at 64 on Unix-like systems, 128 on Windows and 255 on network equipment. The first source that answers wins. Port 62078 is the one reliable sign of an iPhone or iPad. An Android phone is only recognised when it advertises a service or leaves wireless debugging open — with neither, it publishes nothing to go on. Right-clicking or double-clicking a row offers per-host actions: ping it, copy its IP or MAC address, and connect (browser or Terminal.app) over the protocols whose port actually answered. **SSH** asks which account to connect as first — always prefilled with "admin", and restricted to characters that can't break out of the Terminal command. The sweep can be stopped mid-run, and results stay in the window until the next rescan.
  - **Export CSV…** saves the finished results (IP, hostname, MAC, vendor, type, TTL, open ports) as RFC 4180 CSV. Values that would start a spreadsheet formula are neutralized, since hostnames are advertised by other devices on the network.
- **Ping**: a continuous ping in its own window, one per host, with a live latency bar graph covering the last two minutes (lost packets shown in red) and sent/received/loss/last/min/avg/max statistics. Each probe is a one-shot `ping -c 1` once per second rather than a single long-running `ping`, so no child process can outlive the app after a crash or force quit.
- **Notifications**: the "profile applied" banner names the profile, the interface, and the IP address the interface ended up with — polled from `networksetup` for DHCP profiles, whose address is only known once the lease is granted. A rollback alert names the address it restored.
- **Preferences**: launch at login, toggle the "profile applied" notification, and adjust how long to wait before verifying reachability / rolling back.
- **About**: author, contact, app version, build date, and the Swift version it was built with.
- **⌘W closes the front window**. An accessory app shows no menu bar, so the app installs an invisible main menu whose only purpose is to carry that key equivalent.

## Requirements

- macOS 13+
- Swift 5.9+ / Xcode command line tools

## Build & run

For development:

```sh
swift build
swift run
```

For a real, double-clickable app (also needed for **Launch at Login**, which requires a proper bundle identifier):

```sh
./build-app.sh
```

This builds in release mode, assembles `IP Change.app` (icon, `Info.plist`, ad-hoc code signature), quits any previously running instance, and reveals the result in Finder.

The app always runs as an accessory (menu bar only) process — it won't appear in the Dock or Cmd+Tab, whether launched via `swift run` or as a built `.app`.

## Testing

```sh
swift test
```

Unit tests live in `Tests/IPChangeTests` and cover `IPv4Subnet`'s CIDR math, `MACVendorDatabase`'s prefix lookup, CSV export, ping output parsing and statistics, the latency graph's axis scaling, the IP conflict detector's candidate ordering and ARP parsing, the SSH user name validation that keeps a typed name from escaping the Terminal command, the NetBIOS request encoding and name-table parsing, the device type classification, the ping TTL reading, and the Bonjour TXT model parsing — the pieces of the app with no dependency on system state, so they're fully deterministic to test.

## How network changes are applied

Profile changes call `networksetup` directly, with **no privilege elevation**. `networksetup`'s write commands (`-setdhcp`, `-setmanual`, `-setdnsservers`) succeed without a password prompt as long as you're an admin user in the active GUI session — the same reason System Settings' Network pane never re-prompts. A non-admin account, or a non-interactive session, will see the real permissions error from `networksetup` surfaced as an alert instead of failing silently.

## Project layout

| File | Responsibility |
|---|---|
| `main.swift` | Entry point; sets the app as a menu-bar-only accessory. |
| `AppDelegate.swift` | Status item, menu construction, the key-equivalent-only main menu, wiring between everything else. |
| `NetworkMonitor.swift` | Reads active interfaces, IPv4 state, and config method (DHCP/static) via `SystemConfiguration`; notifies on change. |
| `NetworkConfigurator.swift` | Runs `networksetup` to read/apply configuration; reachability checks (ping + ARP fallback). |
| `NetworkProfile.swift` / `ProfileStore.swift` | Profile model and JSON persistence/import/export. |
| `ProfileApplier.swift` | Orchestrates applying a profile: remote-session confirmation, apply, verify, auto-rollback, user-facing alerts. |
| `ProfilesWindowController.swift` | The "Edit Profiles" create/edit/delete UI. |
| `PreferencesWindowController.swift` | The "Preferences" window UI. |
| `AboutWindowController.swift` | The "About" window UI: icon, name, version/build/Swift info, author contact. |
| `AppPreferences.swift` | UserDefaults-backed settings (notification toggle, rollback delay). |
| `LoginItemManager.swift` | Launch-at-login registration via `ServiceManagement` (`SMAppService`) — only functional from a built `.app`. |
| `IPConflictDetector.swift` | Probes whether a static address is already taken on an interface, and searches the subnet for a free one. |
| `RemoteSessionDetector.swift` | Heuristic (`lsof`) check for active SSH/Screen Sharing sessions. |
| `NetworkScanner.swift` / `IPv4Subnet.swift` / `ScanSession.swift` | Subnet enumeration, ping/ARP sweep, hostname resolution, and the live scan state. |
| `NetBIOSNameQuery.swift` | Interface-bound NetBIOS node-status query (UDP 137) and name-table parsing. |
| `BonjourDirectory.swift` | Passive Bonjour browsing, mapping an advertising device's IPv4 address to the name and service types it publishes. |
| `DeviceTypeClassifier.swift` | Turns a host's published model, announcements, open ports, vendor, NetBIOS reply and ping TTL into a device type. |
| `ScanWindowController.swift` | The "Scan Network" results window: live host table, per-host action menu, CSV export. |
| `ScanCSVExporter.swift` | RFC 4180 CSV formatting of scan results, with spreadsheet formula neutralization. |
| `PingSession.swift` | One-shot ping probes on a one-second cadence, output parsing, and running statistics. |
| `PingWindowController.swift` / `LatencyGraphView.swift` | The ping window and its latency bar graph. |
| `MACVendorDatabase.swift` | Generated, embedded IEEE MA-L registry mapping a MAC address prefix to its vendor. |
| `HostConnector.swift` | Per-host actions (copy, HTTP/HTTPS/SSH/Telnet) for scanned hosts — always targets the numeric IP, never the (network-supplied, untrusted) hostname. |
| `NSMenuItem+Info.swift` | Non-highlighting, non-actionable menu row helper (used for read-only info like IP/Subnet/Router). |

## Packaging

`build-app.sh` reuses `Resources/AppIcon.icns` if present and sets the bundle identifier to `com.ipchange.app`. Edit `APP_VERSION` at the top of the script to change the version stamped into `CFBundleVersion` / `CFBundleShortVersionString`. It also stamps the current date and the local `swift --version` into custom `Info.plist` keys, which the About window reads to show the build date and Swift version — both fields fall back to "unknown" under `swift run`, which has no `Info.plist` to read from.
