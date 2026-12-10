# Hauslicht

Hauslicht ist ein nativer iPhone-Prototyp zur Lichtsteuerung. Im Heimnetz verbindet sich die App direkt mit einer Philips Hue Bridge mit CLIP API v2. Die Oberfläche bietet Raumfilter, schnellen Szenenzugriff und eine kompakte Lampenübersicht. Mit Apple-Home-Zugriff zeigt und startet Hauslicht dort gespeicherte Szenen samt Geräteeinstellungen. Hue-Szenen, der Demomodus und die Lichtsteuerung über Home Assistant sind ebenfalls verfügbar.

Die Navigation nutzt native SwiftUI-Komponenten und übernimmt unter iOS 26 oder neuer das Liquid-Glass-Erscheinungsbild des Systems. [Apples Leitfaden zu Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

## Auf dem iPhone testen

Du brauchst ein iPhone mit iOS 17 oder neuer, einen Mac oder Windows-PC und einen Apple Account. Ein kostenloser Apple Account genügt. GitHub Actions baut eine unsignierte IPA, die du vor der Installation mit deinem Apple Account signierst.

1. Melde dich auf GitHub an. Öffne im Repository **Actions → Build iPhone IPA** und wähle den neuesten erfolgreichen Lauf. Lade unter **Artifacts** die Datei `Hauslicht.ipa` herunter. [GitHub zum Download von Build-Artefakten](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)
2. Installiere Sideloadly auf deinem Computer. Unter Windows benötigt Sideloadly die auf der Downloadseite verlinkten Versionen von iTunes und iCloud. [Sideloadly herunterladen](https://sideloadly.io/index.html)
3. Verbinde das entsperrte iPhone per USB und bestätige bei Bedarf **Diesem Computer vertrauen**. Wähle das iPhone in Sideloadly, ziehe `Hauslicht.ipa` in das Fenster, gib deinen Apple Account an und starte die Installation. Folge den Anmeldeaufforderungen in Sideloadly.
4. Aktiviere auf dem iPhone **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus**, starte das iPhone neu und bestätige die Aktivierung. Falls iOS beim Öffnen meldet, dass es dem Entwickler nicht vertraut, wähle unter **Einstellungen → Allgemein → VPN und Geräteverwaltung** dein Entwicklerprofil aus und bestätige das Vertrauen. [Apple zum Entwicklermodus](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Sideloadly-FAQ](https://sideloadly.io/faq.html)
5. Öffne **Hauslicht**. Im Demo-Modus kannst du ein Licht einschalten, den Regler bewegen und **Helligkeit übernehmen** antippen.

Mit dem kostenlosen Apple Account ist die Signatur sieben Tage gültig. Danach kannst du dieselbe IPA mit demselben Account erneut signieren und installieren. [Sideloadly zur Gültigkeit](https://sideloadly.io/faq.html)

### Alternative mit Xcode auf dem Mac

Öffne `Hauslicht.xcodeproj` in einer Xcode-Version, die dein iPhone unterstützt. Melde dich in **Xcode → Settings → Apple Accounts** an. Wähle im Target **Hauslicht** unter **Signing & Capabilities** dein **Personal Team** und aktiviere **Automatically manage signing**. Falls die Bundle-ID schon vergeben ist, ersetze sie durch eine eigene. Verbinde dein iPhone, wähle es in Xcode als Ziel, aktiviere bei Bedarf den Entwicklermodus und drücke **⌘R**. [Apple zur Geräteinstallation](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

## Szenen aus Apple Home

Für Apple Home muss das Signierprofil der installierten App die HomeKit-Berechtigung enthalten. Xcode richtet dafür unter **Signing & Capabilities** die HomeKit-Fähigkeit ein. Die unsignierte IPA aus GitHub Actions erhält ihre Berechtigungen bei der Installation aus dem verwendeten Signierprofil. [Apple zur HomeKit-Berechtigung](https://developer.apple.com/documentation/xcode/configuring-homekit-access)

1. Tippe in Hauslicht auf **Apple Home verbinden** und erlaube den Zugriff bei der iOS-Abfrage.
2. Unter **Szenen** erscheinen die in Apple Home gespeicherten Originale. **Details** zeigt die gespeicherten Zielwerte, etwa Schaltzustand, Helligkeit und Farbe, soweit HomeKit sie bereitstellt.
3. Beim Starten einer Apple-Home-Szene führt HomeKit die gespeicherte Originalszene aus. Unter **Alle Szenen** kannst du nach Namen suchen und die Quelle auswählen.

## Hue Bridge direkt verbinden

1. Verbinde das iPhone mit dem WLAN, in dem deine Hue Bridge erreichbar ist. Öffne in Hauslicht **Geräte verbinden → Hue Bridge → Bridge suchen**. Erlaube den Zugriff aufs lokale Netzwerk, wenn iOS danach fragt.
2. Sobald die Adresse erscheint, drücke die große Taste auf der Hue Bridge und tippe in Hauslicht auf **Bridge koppeln**. Wenn die Suche keine Bridge findet, gib ihre lokale IP-Adresse aus der Hue-App oder deinem Router ein.
3. Öffne **Lampen** zum Schalten oder Dimmen, **Szenen** für die gespeicherten Raum- und Zonenszenen und **Zubehör** für weitere Geräte der Bridge. Ziehe die Ansicht nach unten, um den Stand neu zu laden.

Hauslicht speichert den Zugriffs­schlüssel und den Fingerabdruck des bei der Kopplung gesehenen Bridge-Zertifikats im iOS-Schlüsselbund. Wenn die Bridge nach einem Zertifikatswechsel eine erneute Kopplung verlangt, überprüfe ihre Adresse und wiederhole Schritt 2.

## Lampen über Home Assistant steuern

1. Öffne Home Assistant auf dem Raspberry Pi. Falls es dort noch nicht läuft, folge der [Installationsanleitung für Raspberry Pi](https://www.home-assistant.io/installation/raspberrypi/).
2. Füge in Home Assistant unter **Einstellungen → Geräte & Dienste → Integration hinzufügen** die Integration **Philips Hue** hinzu. Folge den Anweisungen zum Koppeln der Bridge und prüfe, ob sich eine Lampe bereits in Home Assistant schalten lässt. [Philips Hue in Home Assistant](https://www.home-assistant.io/integrations/hue/)
3. Erstelle in Home Assistant unter **Benutzerprofil → Sicherheit → Langlebige Zugriffstoken** ein Token mit dem Namen `Hauslicht`. Kopiere es direkt, da Home Assistant den Wert nur beim Erstellen anzeigt. [Home-Assistant-Dokumentation zur Anmeldung](https://www.home-assistant.io/docs/authentication/)
4. Verbinde das iPhone mit demselben Heimnetz wie den Raspberry Pi. Öffne in Hauslicht die Verbindungseinstellungen. Gib die Basis-URL von Home Assistant ein, beispielsweise `http://homeassistant.local:8123`, und füge das Token ein. Erlaube Hauslicht den Zugriff auf das lokale Netzwerk, wenn iOS danach fragt.
5. Schalte eine Lampe ein oder aus. Bei dimmbaren Lampen kannst du zusätzlich die Helligkeit ändern.

Hauslicht speichert die Verbindungsdaten nach erfolgreicher Anmeldung im iOS-Schlüsselbund. Verwende für HTTP das eigene vertrauenswürdige Heimnetz, da HTTP das Token unverschlüsselt überträgt. Bei eingerichtetem HTTPS gib direkt die HTTPS-Adresse mit gültigem Zertifikat ein.

Wenn die Verbindung fehlschlägt, prüfe zuerst, ob sich die angegebene Adresse auf dem iPhone in Safari öffnen lässt. Verwende in Hauslicht die endgültige Adresse, die Safari nach eventuellen Weiterleitungen anzeigt. Prüfe danach unter **Einstellungen → Datenschutz & Sicherheit → Lokales Netzwerk**, ob Hauslicht Zugriff hat.
