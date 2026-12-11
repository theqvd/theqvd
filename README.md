English · [Español](README.es.md)

# QVD (Quality Virtual Desktop)

QVD is an open source VDI (Virtual Desktop Infrastructure) solution for Linux. Users get Linux desktops running in LXC containers on the server and connect to them from native clients (Linux, Windows, macOS) or from a web browser.

This branch, `QVD-4.5`, holds the source code of the QVD server **4.x series**. The current version is **4.5.2** ("Virtual Tyrell").

## Supported platforms (server 4.5.2)

- Rocky Linux 8, 9 and 10
- Ubuntu 22.04 LTS, 24.04 LTS and 26.04 LTS
- Red Hat Enterprise Linux 10 (packages for customers with a support subscription)

## Install and documentation

- Downloads and package repositories: <https://www.theqvd.com/download>
- QVD 4.5.2 installation guide: <https://docs.theqvd.com/docs/en/4.5/QVDInstallationGuide452.html>
- Client source code: <https://github.com/theqvd/qvd-client-qt>
- Release notes: <https://www.theqvd.com/blog/qvd-4-5-virtual-tyrell-released>

QVD is meant to be installed from the signed packages. This repository is the source those packages are built from.

## Repository layout

| Directory | Content |
|-----------|---------|
| `ext`     | Perl modules and tools of the QVD core (HKD, L7R, VMA, API, administration) |
| `wat`     | Web Administration Tool |
| `up`      | User Portal |
| `helpers` | Auxiliary client and VMA components (USB/IP) |
| `nx`      | Patches to the NX protocol |
| `cups`    | Printing support |
| `windows` | Windows client helpers and installer |
| `misc`    | Stress-testing tools |
| `doc`     | Documentation notes |

## Branches

- `QVD-4.5`: server 4.5.x (default).
- `QVD-4.3`, `QVD-4.2`, `QVD-3`: previous series.

Starting with 4.5.1, each QVD release is published as one commit on top of the previous one, with its own tag (for example `QVD-4.5.2`) and a GitHub release.

## License

QVD is free software, released under the [GNU General Public License version 3](LICENSE). Third-party components keep their own licenses.

## Support

Commercial support, subscriptions and training: <https://www.theqvd.com>. To report a security problem, see [SECURITY.md](SECURITY.md). To contribute, see [CONTRIBUTING.md](CONTRIBUTING.md).
