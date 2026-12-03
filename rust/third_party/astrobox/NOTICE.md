# AstroBox third-party notice

This directory contains source from the AstroBox-NG project, vendored into
Yeyu to reuse its Xiaomi wearable protocol implementation.

| Directory       | Upstream repository                     | License |
|-----------------|-----------------------------------------|---------|
| `core/`         | AstroBox-NG-Module-Core                 | AGPL-3.0 + attribution term |
| `pb/`           | AstroBox-NG-Module-Pb                   | AGPL-3.0 + attribution term |
| `vivo_msgpack/` | AstroBox-NG-Module-Vivo-MsgPack         | see upstream |

Upstream organization: AstralSightStudios (https://github.com/AstralSightStudios).
TODO(maintainer): confirm the exact repository URLs and author names against
each upstream README before release. They were not stated inside the uploaded
sources, so they are not filled in here.

## Attribution term

The upstream Core README adds an attribution requirement on top of AGPL-3.0:
users must credit the project, including (but not limited to) the repository
address and the author's name. The Chinese text is authoritative.

Yeyu must therefore show this attribution in the app (e.g. an "Open source
licenses" screen) in addition to keeping this notice and the upstream
`LICENSE` files.

## Local modifications

See `PATCHES.md`.
