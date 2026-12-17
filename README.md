# PrüfKamera

Ein iPhone als KI-Prüfkamera, als günstige Alternative zu industriellen „All-in-one“-Vision-Sensoren.
Die erste Ausbaustufe ist eine reine Klassifizierung in **iO** und **niO**, die direkt am iPhone angelernt wird.

## Plan

1. **Bauweg ohne Mac** ✓: Ein Mac in der Cloud (GitHub Actions) baut die App als `.ipa`-Datei. Auf dem Windows-PC wird sie mit einer kostenlosen Apple-ID installiert.
2. **Prüf-App** *(aktueller Stand)*: Live-Bild, Anlernen von iO- und niO-Teilen am iPhone, Prüfmodus mit Ergebnis und Statistik, einstellbarer FIFO-Speicher für Bilder, Ergebnisse und Historie, ein simulierter Trigger sowie eine ROI mit Positionsnachführung.
3. **SPS-Anbindung (Beckhoff)**: Trigger und Ergebnis über das Netzwerk, dazu REST zum Testen und Einrichtung für den Dauerbetrieb.
4. **Praxistest**: Trefferquote, Reaktionszeit und Beleuchtung an der Anlage prüfen.
5. **Vergleichstest**: Die Klassifizierung mit dem öffentlichen Datensatz MVTec AD bewerten und mit PatchCore vergleichen. Der Datensatz steht unter CC BY-NC-SA 4.0 und darf nur nicht-kommerziell genutzt werden, also nur zur internen Bewertung.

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

## Bedienung

1. **Einrichten:** iPhone fest montieren, Teil unter die Kamera legen. Unter ⚙︎ Einstellungen bei Bedarf das iPhone-Licht einschalten, warten bis das Bild scharf ist, dann **Belichtung und Fokus fixieren**.
2. **ROI (optional):** Modus „ROI“ wählen, „ROI verwenden“ einschalten, den gelben Rahmen um den Prüfbereich ziehen (Rahmen verschieben, runder Griff = Größe) und mit einem iO-Teil in Normallage **Referenzbild aufnehmen**. Mit „Position nachführen“ sucht die App das Teil bei jeder Prüfung im Suchbereich und schiebt den Rahmen mit. Das funktioniert bei Verschiebung, noch nicht bei Drehung. Wird das Teil nicht gefunden, lautet das Ergebnis niO.
3. **Anlernen:** Modus „Anlernen“ wählen. Für jedes Teil auf **Als iO anlernen** oder **Als niO anlernen** tippen. Etwa 5 Teile je Klasse sind ein guter Anfang. Lernst du nur iO-Teile an, gilt alles deutlich Abweichende als niO (Empfindlichkeit über „Toleranz“ einstellbar).
4. **Prüfen:** Modus „Prüfen“ wählen und **Trigger simulieren** antippen. Ergebnis, Sicherheit und Dauer erscheinen groß, darunter die Statistik.
5. **Historie:** Über das Uhr-Symbol oben links. Die Größe des FIFO-Speichers stellst du in den Einstellungen ein.

## Technik

- SwiftUI-App für iOS 17 und neuer, getestet wird auf einem iPhone 16 Pro.
- Das Xcode-Projekt wird mit [XcodeGen](https://github.com/yonaskolb/XcodeGen) aus `project.yml` erzeugt. Deshalb liegt keine `.xcodeproj`-Datei im Repo.
- Klassifizierung: Apples Vision-Framework berechnet für jedes Bild einen Merkmalsvektor (Feature Print). Ein neues Bild bekommt die Klasse der ähnlichsten angelernten Bilder (k-nächste Nachbarn, k = 3). Alles läuft auf dem iPhone, ohne Internet.
- Positionsnachführung: normierte Kreuzkorrelation (NCC) der Referenz-ROI im verkleinerten Graustufenbild innerhalb des Suchbereichs.
- Der Build läuft über `.github/workflows/build.yml` bei jedem Push auf `main`.
