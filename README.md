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

1. **Einrichten:** Unter Einstellungen → „Kamera und Optik“ die Kamera wählen: Weitwinkel, Ultraweitwinkel, Tele oder **Makro** für Nahaufnahmen. Dort findest du auch Zoom und manuellen Fokus. iPhone fest montieren, Teil unter die Kamera legen. Unter ⚙︎ Einstellungen bei Bedarf das iPhone-Licht einschalten, warten bis das Bild scharf ist, dann **Belichtung und Fokus fixieren**.
2. **ROI (optional):** Modus „ROI“ wählen, „ROI verwenden“ einschalten, den gelben Rahmen um den Prüfbereich ziehen (Rahmen verschieben, runder Griff = Größe) und mit einem iO-Teil in Normallage **Referenzbild aufnehmen**. Mit „Position nachführen“ sucht die App das Teil bei jeder Prüfung im Suchbereich und schiebt den Rahmen mit. Das funktioniert bei Verschiebung, noch nicht bei Drehung. Wird das Teil nicht gefunden, lautet das Ergebnis niO.
3. **Anlernen:** Modus „Anlernen“ wählen. Für jedes Teil auf **Als iO anlernen** oder **Als niO anlernen** tippen. Etwa 10 bis 20 Teile je Klasse sind ein guter Anfang. Die **Lernqualität** zeigt, wie viele der angelernten Teile bei einer Gegenprobe richtig erkannt werden. Lernst du nur iO-Teile an, gilt alles deutlich Abweichende als niO (Empfindlichkeit über „Toleranz“ einstellbar).
4. **Prüfen:** Unter Einstellungen → „iO-Freigabe“ legst du fest, ab welcher Sicherheit ein Teil als iO gilt (z. B. 80 %). Modus „Prüfen“ wählen und **Trigger simulieren** antippen. Ergebnis, Sicherheit und Dauer erscheinen groß, darunter die Statistik. „Intervall“ löst automatisch im eingestellten Takt aus (ab 0,5 s). Bei niO wird der auffälligste Bereich rot markiert.
5. **Historie:** Über das Uhr-Symbol oben links. Die Größe des FIFO-Speichers stellst du in den Einstellungen ein.

### Drei Prüfwerkzeuge (Auswahl in den Einstellungen)

- **Anomalie:** lernt, wie iO aussieht, und meldet Abweichungen. Dafür reichen iO-Teile.
- **Klassifizierung (trainiert):** Lerne iO- und niO-Teile an und tippe im Modus „Anlernen“ auf **Modell trainieren**. Das iPhone trainiert mit Create ML ein Modell. Die Datenaugmentation (Helligkeit, Unschärfe, Rauschen, Ausschnitt, Drehung, Spiegelung) ist in den Einstellungen wählbar. Danach siehst du die Trainings- und Validierungsgenauigkeit.
- **Anomalie fein (Heatmap)** (ab 0.11): wie Anomalie, aber ein Bildnetz prüft jede kleine Bildstelle einzeln und zeigt Abweichungen in einer feinen Heatmap (28 × 28 bis 100 × 100 Stellen, einstellbar). Dafür reichen iO-Teile.

## Technik

- SwiftUI-App für iOS 17 und neuer, getestet wird auf einem iPhone 16 Pro.
- Das Xcode-Projekt wird mit [XcodeGen](https://github.com/yonaskolb/XcodeGen) aus `project.yml` erzeugt. Deshalb liegt keine `.xcodeproj`-Datei im Repo.
- Bewertung (ab 0.4): Anomalie-Erkennung nach Bildbereichen. Die ROI wird in 3×3 Felder geteilt. Für die ganze ROI und jedes Feld berechnet Apples Vision-Framework einen Merkmalsvektor (Feature Print). Jedes Feld wird mit demselben Feld aller iO-Teile verglichen und auf die typische iO-Streuung normiert. Das auffälligste Feld bestimmt den Abweichungswert. Die Schwelle legt die App per Kreuzvalidierung so fest, dass sich die angelernten iO- und niO-Teile am besten trennen. Ohne niO-Teile gilt: Schwelle = größte iO-Abweichung × Toleranz. Alles läuft auf dem iPhone, ohne Internet.
- Klassifizierung (ab 0.5): Create ML `MLImageClassifier` direkt auf dem iPhone, Transfer Learning mit Scene Print (Revision 2) und logistischer Regression, Augmentation über `ImageAugmentationOptions`. Das Modell wird auf dem Gerät kompiliert und über Vision/Core ML ausgeführt.
- Anomalie fein (ab 0.11): PatchCore-Prinzip. WideResNet-50-2 (ImageNet), Schichten 2 und 3, 3×3-gemittelt und per fester Zufallsprojektion auf 256 Kanäle reduziert, als Core ML auf dem iPhone (Umwandlung: `Model/convert_backbone.py`, Workflow „Bildnetz umwandeln“, Release `modell-v1`). Alle Stellen der iO-Teile bilden die Speicherbank (höchstens 60 000, sonst gleichmäßig ausgedünnt). Jede Prüfstelle bekommt den Abstand zur nächsten Bankstelle; die geglättete Karte ist die Heatmap, ihr Maximum der Abweichungswert.
- Positionsnachführung: normierte Kreuzkorrelation (NCC) der Referenz-ROI im verkleinerten Graustufenbild innerhalb des Suchbereichs.
- Der Build läuft über `.github/workflows/build.yml` bei jedem Push auf `main`.

## Export

Unter Einstellungen → **Export** entsteht eine ZIP-Datei mit den angelernten Bildern (nach Klasse sortiert), allen Einstellungen, dem Trainingsbericht, der Lernqualität, der ROI und der Historie mit Bewertungen (`historie.csv` plus Bilder). Teilen kannst du sie per AirDrop, Mail oder über die Dateien-App.
