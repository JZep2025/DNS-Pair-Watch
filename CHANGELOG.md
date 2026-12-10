# Changes

## Version 15, 10 December 2026

The first public version, renamed from Pi-hole watch to DNS Pair Watch.

* The addresses of both Pis, the shared failover address, the port and the temperature limits are now settings. The installer asks for them, and a Settings panel on the dashboard changes them on both Pis at once.
* HTTPS, with a certificate each Pi makes for itself, or your own.
* A help page that explains the objectives, every reading, every button and every setting.
* `install.sh --uninstall` removes the dashboard and keeps your history.
* An existing Pi-hole watch installation is moved across with its history, PIN and backups.
* MIT licence.
