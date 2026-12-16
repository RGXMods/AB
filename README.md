# RGX | Annoyance Blocker

**Less noise. More gameplay.**

RGX | Annoyance Blocker (AB) is a modular World of Warcraft addon built on RGX-Framework. It consolidates unwanted requests, chat spam, intrusive popups, repetitive cinematics, noncritical notifications, and annoying sounds behind conservative, independently configurable blockers.

AB is the successor to RGXBlocks. It is being developed with BLU's interface conventions, safe defaults, trusted-player exceptions, per-client capability catalogs, and automated validation. It does not accept invitations, trades, quests, summons, resurrections, loot rolls, purchases, or other gameplay actions on the player's behalf.

- Slash commands: `/ab` where that command is not already owned by Blizzard, and `/rgxab` everywhere. In `esES` and `esMX`, use `/rgxab` because Blizzard assigns `/ab` to raid warning.
- SavedVariables: `ABDB`
- Canonical development: GitLab `rgxmods/warcraft/AB`

If you used `RGXBlocks`, disable it before enabling `AB` and set up your blockers in `/rgxab`. AB uses its own profile and starts with every blocker off.

Left-click any tile to configure it, even when OFF. Right-click toggles the section. **Group Invites** covers party, raid and guild invitations. **Social Requests** covers Battle.net friend requests, trades and quest shares. Social Requests → Trusted players also controls exceptions for duels and party/raid invites. Block everyone overrides those exceptions.

## Release notes

### v1.0.17

- Updated a source comment; no behavior changes.

### v1.0.16

- Clarified Group Invites and Social Requests and removed redundant icons from settings card headers.

### v1.0.15

- Fixed the Settings addon list showing `Annoyance Blocker` without the family prefix. The category now uses AB's family title, `RGX | Annoyance Blocker`, matching Terrain Indicator, Whisper Invite, Travel Timers, Professions and Blocks. No behavior, blocker or saved-setting changes.

### v1.0.14

- Changing the Framework theme now repaints AB's custom navigation immediately alongside the Framework-owned header, cards and switches. v1.0.13 resolved the colors on the next navigation repaint; this release closes the live-update gap.

### v1.0.13

- Fixed options navigation using hard-coded red while Framework headers, cards and switches followed the global theme. Navigation now resolves the same active brand color on every repaint.
- With the global override off, AB keeps its RGX red brand. Dark primaries are lightened only for active text so labels remain readable; borders and selected fills keep the exact resolved color.

### v1.0.12

- Fixed every blocker that reads an event payload: Framework event callbacks receive the event name first, so Duels, Groups, Movies and shared-quest handlers were checking the event name instead of the player or cinematic.
- Fixed guildless characters failing open as trusted. A character with no guild now has a known empty roster instead of an unavailable one, so strangers are blocked again. A missing guild API still fails open.
- Fixed chat filters reading the chat frame as the message text. Repeated-message hiding and friend online/offline hiding now use the real client filter arguments, and literal `|` characters are treated as ordinary message text.
- Shared-quest detection queries the quest unit token instead of passing a display name to `UnitIsPlayer`/`UnitInParty`.
- No default changes: every blocker and every section master still starts OFF.

### v1.0.11

- The header bug icon now opens Debug as a page inside options, exactly like Terrain Indicator. No popout window.
- The page is the shared framework debug page: one 44px band with the icon, title, hint, ON/OFF status and master switch, then a two-column Debug Scopes card with a description under every scope.
- Copy diagnostics moved to `/rgxab diag`; the debug page no longer carries a separate button.
- Require RGX-Framework 2.28.6.

### v1.0.10

- Require RGX-Framework 2.28.5, which reopens the addon’s Settings page after the Blizzard Settings window is closed on Classic Era.

### v1.0.9

- Fix Debug Options opening behind the Options window on Classic Era. Verified on Era 1.15.9.71313 and Forever 1.60.1.71346.

### v1.0.8

- Use AB’s own 64px CurseForge project icon in the AddOns list and Settings. Match BLU card gutters and apply AB colours to debug scopes.

### v1.0.7

- Open the bug button for session-only Debug Options, two columns of scopes and Copy diagnostics. Escape returns to the previous page.
- Profile changes and pause/resume repaint the navigation immediately. Only Social splits its settings into two columns.
- Requires RGX-Framework 2.28.3 for section icons and the CurseForge artwork.

### v1.0.4–1.0.6

- Added grouped navigation, header switches, Activity totals and the single diagnostics entry. Fixed tile clicks and hover errors.

### v1.0.3

- The options panel now opens inside Blizzard Settings with the shared sidebar header, AB brand and a short banner, matching BLU and SQP.

### v1.0.2

- Header icon and storefront corrections.

### v1.0.1

- Fit all eight category tiles and their labels inside Blizzard Settings.

### v1.0.0

- Added eight independently configurable blocker categories for WoW Forever and Classic Era.
- Added a Settings grid with left-click navigation and right-click section toggles.
- Added trusted-player exceptions and controls to restore native settings when blockers are disabled.
