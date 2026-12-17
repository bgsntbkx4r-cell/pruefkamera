# PrüfKamera

Ein iPhone als KI-Prüfkamera, als günstige Alternative zu industriellen „All-in-one“-Vision-Sensoren.
Die erste Ausbaustufe ist eine reine Klassifizierung in **iO** und **niO**, die direkt am iPhone angelernt wird.

## Plan

1. **Bauweg ohne Mac** *(aktueller Stand)*: Ein Mac in der Cloud (GitHub Actions) baut die App als `.ipa`-Datei. Auf dem Windows-PC wird sie mit einer kostenlosen Apple-ID installiert.
2. **Prüf-App**: Live-Bild, Anlernen von iO- und niO-Teilen am iPhone, Prüfmodus mit Ergebnis und Statistik, einstellbarer FIFO-Speicher für Bilder, Ergebnisse und Historie sowie ein simulierter Trigger.
3. **SPS-Anbindung (Beckhoff)**: Trigger und Ergebnis über das Netzwerk, dazu REST zum Testen und Einrichtung für den Dauerbetrieb.
4. **Praxistest**: Trefferquote, Reaktionszeit und Beleuchtung an der Anlage prüfen.

## App auf das iPhone bringen (Windows, kostenlos)

Du brauchst einmalig:

- **iTunes** und **iCloud für Windows**, und zwar die Versionen direkt von apple.com und nicht aus dem Microsoft Store. Sideloadly benötigt sie, um mit dem iPhone zu sprechen.
- **[Sideloadly](https://sideloadly.io)** für Windows.
- Eine normale, kostenlose **Apple-ID**.

Bei jeder neuen Version gehst du so vor:

1. Lade unter **Releases → „Neueste Version“** die Datei `PruefKamera.ipa` herunter.
2. Schließe das iPhone per USB an den PC an und tippe auf dem iPhone auf „Vertrauen“.
3. Öffne Sideloadly, ziehe die `.ipa` hinein, gib deine Apple-ID ein und klicke auf **Start**.
4. Nur beim ersten Mal:
   - Gehe auf dem iPhone zu **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus**, schalte ihn ein und starte das iPhone neu.
   - Gehe zu **Einstellungen → Allgemein → VPN & Geräteverwaltung**, wähle deine Apple-ID und tippe auf **Vertrauen**.
5. Starte die App „PrüfKamera“ und erlaube den Kamerazugriff.

**Wichtig:** Mit einer kostenlosen Apple-ID läuft die App nach **7 Tagen** ab. Danach wiederholst du einfach Schritt 3. Deine Daten in der App bleiben dabei erhalten, solange du die App vorher nicht löschst.

## Technik

- SwiftUI-App für iOS 17 und neuer, getestet wird auf einem iPhone 16 Pro.
- Das Xcode-Projekt wird mit [XcodeGen](https://github.com/yonaskolb/XcodeGen) aus `project.yml` erzeugt. Deshalb liegt keine `.xcodeproj`-Datei im Repo.
- Der Build läuft über `.github/workflows/build.yml` bei jedem Push auf `main`.
