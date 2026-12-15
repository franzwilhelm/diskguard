# Utgivelser

Repo: `franzwilhelm/diskguard`. Appidentiteten `no.franzvonderlippe.DiskGuard` må aldri endres.

## Bygg og installer fra kildekoden

```sh
./scripts/install.sh
```

Bygger, installerer i `~/Applications` og starter appen på nytt.

## Lag en utgivelse

1. Oppdater versjon og byggenummer i `Resources/Info.plist`, og skriv `RELEASE_NOTES.md`.
2. Kjør `./scripts/release.sh`.
3. Publiser med kommandoen skriptet skriver ut, for eksempel:

```sh
gh release create v1.0.0 dist/release/v1.0.0/* \
  --repo franzwilhelm/diskguard --target main \
  --title 'DiskGuard 1.0.0' --notes-file RELEASE_NOTES.md
```

Utgivelsen inneholder:

- `DiskGuard-<VERSJON>-macos-arm64.zip`: appen.
- `install.sh`: installasjonsskript med fast URL og SHA-256 for akkurat denne pakken.
- `appcast.xml`: Sparkle-feeden installerte apper oppdaterer seg fra.
- `SHA256SUMS`: kontrollsummer for de tre filene.

Last alltid opp alle fire samtidig. Bytt aldri arkivet alene: lag heller en ny versjon.

## Signering av oppdateringer

`release.sh` signerer arkivet med EdDSA-nøkkelen i utgivelsesmaskinens nøkkelring, samme
nøkkel som Dikta bruker. Den offentlige nøkkelen står som `SUPublicEDKey` i
`Resources/Info.plist`. Byttes maskin, eksporter nøkkelen med
`.build/artifacts/sparkle/Sparkle/bin/generate_keys -x fil` og importer med `-f fil`.
Mistes den, kan installerte apper ikke oppdatere seg.

Appen signeres ad hoc. `DISKGUARD_SIGNING_IDENTITY` kan angi et sertifikat; notarisering
er ikke satt opp.

## Lokal kontroll uten publisering

```sh
DISKGUARD_INSTALL_DIR="$(mktemp -d)/Applications" DISKGUARD_NO_START=1 \
DISKGUARD_ARCHIVE_PATH="$PWD/dist/release/v1.0.0/DiskGuard-1.0.0-macos-arm64.zip" \
bash dist/release/v1.0.0/install.sh
```
