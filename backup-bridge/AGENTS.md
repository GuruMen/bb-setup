# Backup Bridge

Bridge lives in this directory. Keep BB Setup application sources and release workflow separate.

- Read README.ru.md for Windows PowerShell 5.1 installation and usage.
- Validate backup and restore on both synthetic instances, including a SQLite record in WAL and a fresh restore index.
- Keep machine settings, databases, archives, photos, and tools outside the Git checkout.
- Test USB changes against the existing Recovery Kit. Do not copy live SQLite files or automatically start restored BB profiles.
