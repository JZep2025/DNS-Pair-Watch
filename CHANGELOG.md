# Changes

## Version 16, 12 December 2026

* A Restart button on each card, with the same safeguards as the other tasks: PIN, the other Pi must answer DNS, one Pi at a time.
* A Terminal button on each card that opens your own terminal with ssh to that Pi. The SSH user is a new setting.
* The board revision and its maker, the memory type and speed, and the boot firmware date in the Hardware section.
* A Peripherals section: USB, PCIe, HAT, displays, cameras, Wi-Fi, Bluetooth and network ports with their details.
* Pi-hole in a Docker container is supported. The installer finds the container by itself. Upgrading Pi-hole is then left to the container image.
* Any Debian or Ubuntu machine works, not only a Raspberry Pi. Readings only a Pi has show that they are not measured there.

## Version 15, 10 December 2026

The first public version, renamed from Pi-hole watch to DNS Pair Watch.

* The addresses of both Pis, the shared failover address, the port and the temperature limits are now settings. The installer asks for them, and a Settings panel on the dashboard changes them on both Pis at once.
* HTTPS, with a certificate each Pi makes for itself, or your own.
* A help page that explains the objectives, every reading, every button and every setting.
* `install.sh --uninstall` removes the dashboard and keeps your history.
* An existing Pi-hole watch installation is moved across with its history, PIN and backups.
* MIT licence.
