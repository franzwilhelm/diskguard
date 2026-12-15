# DiskGuard

Diskvakt i menylinjen for macOS. Viser ledig plass, rydder trygt når det blir trangt,
og stopper løpske test- og byggeprosesser før Mac-en går tom for minne eller disk.

## Installer

Krever **Apple Silicon og macOS 14+**. Ingen Xcode eller Homebrew.

```sh
curl -fsSL https://github.com/franzwilhelm/diskguard/releases/latest/download/install.sh | bash
```

DiskGuard starter med en gang og ved hver innlogging. Appen sjekker etter oppdateringer
én gang i døgnet, og har «Se etter oppdateringer …» i menyen.
Appen er ikke notarisert ennå; macOS kan kreve «Åpne likevel» under Personvern og sikkerhet.
Oppryddingen bruker `/usr/bin/python3`, som følger med Xcode Command Line Tools.

## Hva den gjør

**Rydder** én gang i døgnet, når ledig plass går under 15 GiB, og når du velger «Rydd nå».
Bare ting som lages på nytt av seg selv:

- Komprimerer Claude Code- og Codex-transkripter eldre enn 30 dager (gzip, ingenting slettes).
- Sletter midlertidige Playwright- og Puppeteer-profiler eldre enn ett døgn.
- Sletter gamle Codex-versjoner, men beholder den du bruker.
- Begrenser Spotify-cachen til 1 GB når Spotify er avsluttet.
- Kjører `uv cache prune --force`, `brew cleanup` og `docker builder prune` (beholder 4 GB), samt `fstrim` i Colima-VM-en hvis den kjører.

**Varsler** når ledig plass er under 10 GiB.

**Stopper prosesser** når minnetrykket er kritisk eller disken er under 5 GiB, to målinger på rad.
Bare test- og byggekjøringer (vitest, jest, pytest, tsc, dbt …) som kjører i arbeidsmappen din,
den største først. Editorer, nettlesere, databaser, Docker, AI-agenter og interaktive
skall røres aldri. Slå det av i menyen med «Automatisk stopp».

Logger ligger i `~/Library/Logs/DiskGuard`.

## Innstillinger

Arbeidsmappen er `~/Programming` som standard. Endre med `defaults`, og start appen på nytt:

```sh
defaults write no.franzvonderlippe.DiskGuard workRoot ~/Code
defaults write no.franzvonderlippe.DiskGuard autoCleanGiB -float 20
defaults write no.franzvonderlippe.DiskGuard extraRunners -array mytool
defaults write no.franzvonderlippe.DiskGuard runnerSubcommands -array "mytool verify"
```

Andre nøkler: `notifyGiB`, `diskStopGiB`, `memCriticalLevel`, `memFreeCriticalPct`,
`extraWrappers`, `dryRun` (`1` logger bare hva som ville blitt stoppet).

**Egne ryddesteg:** legg kjørbare filer i `~/.config/diskguard/hooks/`. De kjøres ved hver
rydding med `daily`, `threshold` eller `manual` som argument.

**Hvilke prosesser kan stoppes nå?**

```sh
~/Applications/DiskGuard.app/Contents/MacOS/DiskGuard --explain
```

## Avinstaller

```sh
launchctl bootout gui/$(id -u)/no.franzvonderlippe.DiskGuard
rm -rf ~/Applications/DiskGuard.app ~/Library/LaunchAgents/no.franzvonderlippe.DiskGuard.plist
```

[Bygg og utgivelser](RELEASING.md) · MIT-lisens
