# RGX | Annoyance Blocker

**Less noise. More gameplay.**

RGX | Annoyance Blocker (AB) is a modular World of Warcraft addon built on RGX-Framework. It consolidates unwanted requests, chat spam, intrusive popups, repetitive cinematics, noncritical notifications, and annoying sounds behind conservative, independently configurable blockers.

AB is the successor to RGXBlocks. It is being developed with BLU's interface conventions, safe defaults, trusted-player exceptions, per-client capability catalogs, and automated validation. It does not accept invitations, trades, quests, summons, resurrections, loot rolls, purchases, or other gameplay actions on the player's behalf.

- Slash commands: `/ab` where that command is not already owned by Blizzard, and `/rgxab` everywhere. In `esES` and `esMX`, use `/rgxab` because Blizzard assigns `/ab` to raid warning.
- SavedVariables: `ABDB`
- Initial target version: `1.0.0`
- Canonical development: GitLab `rgxmods/warcraft/AB`

The implementation inventory, supported client matrix, installation packages, and live-verification status are finalized through the v1.0.0 merge request. No stable release is implied by this repository initialization.

## Release notes

### v1.0.0

- Added eight independently configurable blocker categories for WoW Forever and Classic Era.
- Added a Settings grid with left-click navigation and right-click section toggles.
- Added trusted-player exceptions and controls to restore native settings when blockers are disabled.
