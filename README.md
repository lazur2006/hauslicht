# Hauslicht

Hauslicht ist ein nativer iPhone-Prototyp zur Lichtsteuerung. Die App startet mit Beispiellichtern im Demo-Modus. Im Heimnetz kann sie die Lampen deiner Philips Hue Bridge über Home Assistant auf dem Raspberry Pi ein- und ausschalten sowie dimmen. Apple Watch, Siri und der Fernzugriff sind für diese Version noch offen.

## Auf dem iPhone testen

Du brauchst einen Mac mit Xcode, das die iOS-Version deines iPhones unterstützt, und ein iPhone mit iOS 17 oder neuer. Ein kostenloser Apple Account genügt für den Test per Xcode.

1. Entpacke die heruntergeladene ZIP-Datei oder klone das Projekt von GitHub. Öffne `Hauslicht.xcodeproj` in Xcode.
2. Melde dich in **Xcode → Settings → Apple Accounts** mit deinem Apple Account an. Wähle im Projekt das Target **Hauslicht**, aktiviere unter **Signing & Capabilities** die Option **Automatically manage signing** und wähle dein **Personal Team**. Falls Xcode meldet, dass die Bundle-ID vergeben ist, ändere sie in eine eindeutige ID, etwa `de.deinname.hauslicht`.
3. Verbinde das iPhone per USB mit dem Mac, entsperre es und bestätige bei Bedarf **Diesem Computer vertrauen**. Wenn Xcode den Entwicklermodus verlangt, aktiviere ihn auf dem iPhone unter **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus**, starte es neu und bestätige die Aktivierung.
4. Wähle oben in Xcode das iPhone als Ziel für **Hauslicht** und drücke **⌘R**. Im Demo-Modus kannst du sofort ein Licht einschalten, den Regler bewegen und **Helligkeit übernehmen** antippen.

Mit dem Personal Team läuft das Bereitstellungsprofil nach sieben Tagen ab. Starte die App dann erneut über Xcode, um sie neu zu installieren. [Apple zur Geräteinstallation](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) · [Apple zum Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## Echte Hue-Lampen steuern

1. Öffne Home Assistant auf dem Raspberry Pi. Falls es dort noch nicht läuft, folge der [Installationsanleitung für Raspberry Pi](https://www.home-assistant.io/installation/raspberrypi/).
2. Füge in Home Assistant unter **Einstellungen → Geräte & Dienste → Integration hinzufügen** die Integration **Philips Hue** hinzu. Folge den Anweisungen zum Koppeln der Bridge und prüfe, ob sich eine Lampe bereits in Home Assistant schalten lässt. [Philips Hue in Home Assistant](https://www.home-assistant.io/integrations/hue/)
3. Erstelle in Home Assistant unter **Benutzerprofil → Sicherheit → Langlebige Zugriffstoken** ein Token mit dem Namen `Hauslicht`. Kopiere es direkt, da Home Assistant den Wert nur beim Erstellen anzeigt. [Home-Assistant-Dokumentation zur Anmeldung](https://www.home-assistant.io/docs/authentication/)
4. Verbinde das iPhone mit demselben Heimnetz wie den Raspberry Pi. Öffne in Hauslicht die Verbindungseinstellungen. Gib die Basis-URL von Home Assistant ein, beispielsweise `http://homeassistant.local:8123`, und füge das Token ein. Erlaube Hauslicht den Zugriff auf das lokale Netzwerk, wenn iOS danach fragt.
5. Schalte eine Lampe ein oder aus. Bei dimmbaren Lampen kannst du zusätzlich die Helligkeit ändern.

Hauslicht speichert die Verbindungsdaten nach erfolgreicher Anmeldung im iOS-Schlüsselbund. Verwende für HTTP das eigene vertrauenswürdige Heimnetz, da HTTP das Token unverschlüsselt überträgt. Bei eingerichtetem HTTPS gib direkt die HTTPS-Adresse mit gültigem Zertifikat ein.

Wenn die Verbindung fehlschlägt, prüfe zuerst, ob sich die angegebene Adresse auf dem iPhone in Safari öffnen lässt. Verwende in Hauslicht die endgültige Adresse, die Safari nach eventuellen Weiterleitungen anzeigt. Prüfe danach unter **Einstellungen → Datenschutz & Sicherheit → Lokales Netzwerk**, ob Hauslicht Zugriff hat.
