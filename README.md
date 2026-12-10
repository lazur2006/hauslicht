# ray

ray ist eine native iPhone-App zur Lichtsteuerung. Sie verbindet sich im Heimnetz über HTTPS direkt mit einer Philips Hue Bridge mit CLIP API v2. Die Oberfläche bietet Raumfilter, Szenenfavoriten und eine kompakte Lampenübersicht. Eigene Szenen speichert ray auf dem iPhone und bereitet sie auf der Hue Bridge vor, damit sie sich mit einem einzigen Befehl aktivieren lassen.

Die Navigation nutzt native SwiftUI-Komponenten und übernimmt unter iOS 26 oder neuer das Liquid-Glass-Erscheinungsbild des Systems. [Apples Leitfaden zu Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

## Entwicklung unter Linux

Im Branch `ray-testflight` baut und signiert GitHub Actions den aktuellen Commit als Entwicklungsbuild. Das lokale Skript lädt das verschlüsselte Paket herunter, installiert es per USB und prüft die installierte Version. Verbinde das entsperrte iPhone mit dem Rechner und lass zur Installation den Home-Bildschirm sichtbar.

```bash
./scripts/install-device-build
```

Auf Linux braucht das Skript Bash, `git`, ein angemeldetes `gh`, `jq`, `age` mit `age-keygen`, Python 3 und eine aktuelle Version von `pymobiledevice3` mit `apps install --streaming`. Das iPhone muss im Apple-Developer-Team registriert und im Ad-Hoc-Profil des GitHub-Environments `device-build` enthalten sein. [Apple zur Ad-Hoc-Signierung](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile)

## Auf dem iPhone testen

Du brauchst ein iPhone mit iOS 17 oder neuer, einen Mac oder Windows-PC und einen Apple Account. Ein kostenloser Apple Account genügt. GitHub Actions baut eine unsignierte IPA, die du vor der Installation mit deinem Apple Account signierst.

1. Melde dich auf GitHub an. Öffne im Repository **Actions → Build iPhone IPA** und wähle den neuesten erfolgreichen Lauf. Lade unter **Artifacts** die Datei `ray.ipa` herunter. [GitHub zum Download von Build-Artefakten](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)
2. Installiere Sideloadly auf deinem Computer. Unter Windows benötigt Sideloadly die auf der Downloadseite verlinkten Versionen von iTunes und iCloud. [Sideloadly herunterladen](https://sideloadly.io/index.html)
3. Verbinde das entsperrte iPhone per USB und bestätige bei Bedarf **Diesem Computer vertrauen**. Wähle das iPhone in Sideloadly, ziehe `ray.ipa` in das Fenster, gib deinen Apple Account an und starte die Installation. Folge den Anmeldeaufforderungen in Sideloadly.
4. Aktiviere auf dem iPhone **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus**, starte das iPhone neu und bestätige die Aktivierung. Falls iOS beim Öffnen meldet, dass es dem Entwickler nicht vertraut, wähle unter **Einstellungen → Allgemein → VPN und Geräteverwaltung** dein Entwicklerprofil aus und bestätige das Vertrauen. [Apple zum Entwicklermodus](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Sideloadly-FAQ](https://sideloadly.io/faq.html)
5. Öffne **ray**. Im Demo-Modus kannst du ein Licht einschalten, den Regler bewegen und **Helligkeit übernehmen** antippen.

Mit dem kostenlosen Apple Account ist die Signatur sieben Tage gültig. Danach kannst du dieselbe IPA mit demselben Account erneut signieren und installieren. [Sideloadly zur Gültigkeit](https://sideloadly.io/faq.html)

### Alternative mit Xcode auf dem Mac

Öffne `Hauslicht.xcodeproj` in einer Xcode-Version, die dein iPhone unterstützt. Melde dich in **Xcode → Settings → Apple Accounts** an. Wähle im Target **Hauslicht** unter **Signing & Capabilities** dein Entwicklerteam und aktiviere **Automatically manage signing**. Falls dein Team die Bundle-ID `afterglow.ray` nicht verwaltet, ersetze sie durch eine eigene. Verbinde dein iPhone, wähle es in Xcode als Ziel, aktiviere bei Bedarf den Entwicklermodus und drücke **⌘R**. [Apple zur Geräteinstallation](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

## Hue Bridge direkt verbinden

1. Verbinde das iPhone mit dem WLAN, in dem deine Hue Bridge erreichbar ist. Öffne in ray **Hue Bridge verbinden → Bridge suchen**. Erlaube den Zugriff aufs lokale Netzwerk, wenn iOS danach fragt.
2. Sobald die Adresse erscheint, drücke die große Taste auf der Hue Bridge und tippe in ray auf **Bridge koppeln**. Wenn die Suche keine Bridge findet, gib ihre lokale IP-Adresse aus der Geräteliste deines Routers ein.
3. Öffne **Licht** zum Schalten oder Dimmen, **Szenen** für deine eigenen Szenen und die Vorgaben der Bridge und **Zubehör** für weitere Geräte. Ziehe die Ansicht nach unten, um den Stand neu zu laden.

ray speichert den Zugriffs­schlüssel und den Fingerabdruck des bei der Kopplung gesehenen Bridge-Zertifikats im iOS-Schlüsselbund. Wenn die Bridge nach einem Zertifikatswechsel eine erneute Kopplung verlangt, überprüfe ihre Adresse und wiederhole Schritt 2.

## Eigene Szenen

Über **Szenen** kannst du die aktuellen Einstellungen ausgewählter Hue-Lampen als eigene Szene speichern oder Szenen als JSON importieren. Tippe auf den Szenennamen, um die gespeicherten Zielwerte zu sehen. Mit dem Wiedergabesymbol startest du die Szene im Heimnetz über die Hue Bridge.
