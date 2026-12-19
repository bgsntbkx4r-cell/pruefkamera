# PrüfKamera

Ein iPhone als KI-Prüfkamera, als günstige Alternative zu industriellen „All-in-one“-Vision-Sensoren.
Die App prüft Teile auf **iO** und **niO**. Angelernt wird direkt am iPhone. Optional bewertet ein lokales Bild-Sprachmodell auf dem PC (LM Studio) die Bilder und gibt dem Bediener einen Hinweis.

## Plan

1. **Bauweg ohne Mac** ✓: Ein Mac in der Cloud (GitHub Actions) baut die App als `.ipa`-Datei. Auf dem Windows-PC wird sie mit einer kostenlosen Apple-ID installiert.
2. **Prüf-App** ✓: Live-Bild, Anlernen am iPhone, vier Prüfwerkzeuge, Ergebnis und Statistik, FIFO-Historie, simulierter Trigger (einmal oder im Intervall), ROI mit Nachführung (Verschiebung und Drehung), Heatmap, Export.
3. **Vergleichstest** ✓: Bewertung mit dem öffentlichen Datensatz MVTec AD und Vergleich mit PatchCore (siehe [Benchmark/ERGEBNIS.md](Benchmark/ERGEBNIS.md)). Der Datensatz steht unter CC BY-NC-SA 4.0 und darf nur nicht-kommerziell genutzt werden, also nur zur internen Bewertung.
4. **KI-Sprachmodell** *(aktueller Stand)*: Prüfung mit einem lokalen Bild-Sprachmodell (z. B. Qwen2.5-VL-7B in LM Studio) auf dem PC, mit Bildzustand und Meldung für den Bediener. Später: Merkmale im Bild markieren lassen, z. B. für ein HMI.
5. **SPS-Anbindung (Beckhoff)** *(zurückgestellt)*: Trigger und Ergebnis über das Netzwerk (voraussichtlich ADS), dazu REST zum Testen.
6. **Praxistest**: Trefferquote, Reaktionszeit und Beleuchtung an der Anlage prüfen.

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

**Programme:** Tippe oben auf den Programmnamen. Jedes Programm ist ein eigener Speicherplatz für eine Prüfanwendung, z. B. „Kugelschreiber Mine“: Werkzeug, Kamera, Licht, ROI, angelernte Bilder, trainiertes Modell, KI-Texte, Historie und Statistik. Neue Programme legst du leer oder als Kopie des aktiven an. Die Adresse des KI-Servers gilt für alle Programme.

1. **Einrichten:** Unter Einstellungen → „Kamera und Optik“ die Kamera wählen: Weitwinkel, Ultraweitwinkel, Tele oder **Makro** für Nahaufnahmen. Dort findest du auch Zoom und manuellen Fokus. iPhone fest montieren, Teil unter die Kamera legen. Unter ⚙︎ Einstellungen bei Bedarf das iPhone-Licht einschalten, warten bis das Bild scharf ist, dann **Belichtung und Fokus fixieren**.
2. **ROI (optional):** Modus „ROI“ wählen, „ROI verwenden“ einschalten, den gelben Rahmen um den Prüfbereich ziehen (Rahmen verschieben, runder Griff = Größe) und mit einem iO-Teil in Normallage **Referenzbild aufnehmen**. Mit „Position nachführen“ sucht die App das Teil bei jeder Prüfung im Suchbereich und schiebt den Rahmen mit. Als Bezug dient entweder der ROI-Inhalt oder ein eigenes **Merkmal** (blauer Rahmen, z. B. eine Kante oder Beschriftung, die bei iO und niO gleich aussieht). Mit „Drehung suchen ± X°“ findet die App auch gedrehte Teile, die ROI dreht mit und das Prüfbild wird gerade ausgerichtet. Wird das Teil nicht gefunden, lautet das Ergebnis niO.
3. **Anlernen:** Modus „Anlernen“ wählen. Unter **„Kamera einstellen“** stellst du Objektiv, Zoom, Fokus, Licht und Fixierung direkt am Live-Bild ein. Beim ersten angelernten Teil fixiert die App Belichtung und Fokus und **sperrt Kamera und ROI**, damit alle Bilder zusammenpassen. Entsperren geht über „Entsperren“: entweder angelernte Bilder löschen und neu anlernen oder bewusst ändern und Bilder behalten. Für jedes Teil auf **Als iO anlernen** oder **Als niO anlernen** tippen. Etwa 10 bis 20 Teile je Klasse sind ein guter Anfang. Die **Lernqualität** zeigt, wie viele der angelernten Teile bei einer Gegenprobe richtig erkannt werden. Lernst du nur iO-Teile an, gilt alles deutlich Abweichende als niO (Empfindlichkeit über „Toleranz“ einstellbar).
4. **Prüfen:** Unter Einstellungen → „iO-Freigabe“ legst du fest, ab welcher Sicherheit ein Teil als iO gilt (z. B. 80 %). Modus „Prüfen“ wählen und **Trigger simulieren** antippen. Ergebnis, Sicherheit und Dauer erscheinen groß, darunter die Statistik. „Intervall“ löst automatisch im eingestellten Takt aus (ab 0,5 s). Bei niO wird der auffälligste Bereich rot markiert. Der Flammen-Knopf oben rechts im Bild blendet die Heatmap ein.
5. **Statistik:** Tippe im Prüfmodus auf die Zähler. Du siehst Prüfungen, iO/niO-Quote und Prüfzeit (Ø, kürzeste, längste) des aktiven Programms sowie den Verlauf aus der Historie.
6. **Referenzbild als Overlay:** Der Knopf mit den Ebenen oben rechts im Bild blendet das zuletzt angelernte iO-Teil halbtransparent über das Live-Bild, damit du Teile immer gleich hinlegst.
7. **Historie:** Über das Uhr-Symbol oben links. Falsch bewertete Bilder lernst du in der Einzelansicht mit „Als iO anlernen“ bzw. „Als niO anlernen“ direkt an. In der Einzelansicht wischst du zur vorherigen oder nächsten Prüfung. Angelernte Bilder tippst du im Modus „Anlernen“ an, um sie groß anzusehen und durchzublättern. Die Größe des FIFO-Speichers stellst du in den Einstellungen ein.

### Vier Prüfwerkzeuge (Auswahl in den Einstellungen)

- **Anomalie:** lernt, wie iO aussieht, und meldet Abweichungen. Dafür reichen iO-Teile.
- **Klassifizierung (trainiert):** Lerne iO- und niO-Teile an und tippe im Modus „Anlernen“ auf **Modell trainieren**. Das iPhone trainiert mit Create ML ein Modell. Die Datenaugmentation (Helligkeit, Unschärfe, Rauschen, Ausschnitt, Drehung, Spiegelung) ist in den Einstellungen wählbar. Danach siehst du die Trainings- und Validierungsgenauigkeit. Die **Bekannt-Prüfung** sorgt dafür, dass Bilder, die keinem angelernten Teil ähneln (leere Unterlage, Hand), niO „Unbekannt“ werden.
- **Anomalie fein (Heatmap)** (ab 0.11, empfohlen): wie Anomalie, aber ein Bildnetz prüft jede kleine Bildstelle einzeln und zeigt Abweichungen in einer feinen Heatmap (28 × 28 bis 100 × 100 Stellen, einstellbar). Dafür reichen iO-Teile, z. B. um unbekannte Fremdkörper zu finden. Mit der **Flächen-Regel** wird ein Teil erst niO, wenn eine zusammenhängende Mindestfläche auffällig ist.
- **KI-Sprachmodell (PC)** (ab 0.15): siehe nächster Abschnitt.

### KI-Sprachmodell mit LM Studio

Das ROI-Bild geht an ein Bild-Sprachmodell auf einem PC im selben Netz. Getestet ist **Qwen2.5-VL-7B** in [LM Studio](https://lmstudio.ai) auf einer Grafikkarte mit 12 GB; eine Antwort dauert dort unter einer Sekunde.

**Am PC (einmalig):**
1. LM Studio installieren, ein Bild-Sprachmodell laden (z. B. `qwen2.5-vl-7b`).
2. Unter „Developer“ den Server starten und **„Im lokalen Netzwerk bereitstellen“** einschalten. Dort steht auch die IP-Adresse des PCs.
3. LM Studio in der Windows-Firewall für private Netzwerke erlauben (Port 1234).

**In der App** (Einstellungen → Prüfwerkzeug „KI-Sprachmodell (PC)“):
1. Serveradresse eintragen, z. B. `http://192.168.178.20:1234`, und **„Verbindung testen und Modelle laden“** antippen. iOS fragt einmal nach dem Zugriff aufs lokale Netzwerk. Danach wählst du das Modell aus einer Liste aller in LM Studio heruntergeladenen Modelle (markiert mit „Bild“, wenn es Bilder verarbeiten kann, und „geladen“). Die Liste wird beim Öffnen der Einstellungen automatisch aktualisiert.
2. **Anwendung beschreiben** und das **erwartete Teil** eintragen (z. B. „ein Kugelschreiber“).
3. **Prüfart** wählen:
   - **Ja/Nein-Frage** (empfohlen): eine beobachtbare Frage, z. B. „Ist die Kugelschreibermine sichtbar?“, und festlegen, ob „Ja“ iO oder niO bedeutet. Das Modell beantwortet nur die Frage, iO/niO bestimmt die App.
   - **Freie Anweisung:** Das Modell entscheidet iO/niO selbst.
   **Tipp:** Statt die Texte selbst zu schreiben, legst du ein iO-Teil unter die Kamera und tippst im Modus „Anlernen“ auf **„Prüftexte vom Modell erstellen lassen“**. Das Modell schlägt aus dem Bild (bei aktiver ROI nur der Ausschnitt) Anwendungsbeschreibung, erwartetes Teil und eine Ja/Nein-Frage vor, optional mit dem zuletzt angelernten niO-Teil als Gegenbeispiel und einem Stichwort, worauf es ankommt. Mit **„Teileart allgemein“** beschreibt es nur, was jedes solche Teil hat (für beliebige Ausführungen), mit **„Genau dieses Teil“** auch Farbe, Form und Aufdruck. Du prüfst und änderst den Vorschlag und übernimmst ihn mit einem Tipp.
4. Optional **Beispielbilder mitschicken**: je 1 bis 3 der zuletzt angelernten iO- und niO-Teile. Das verbessert die Treffsicherheit meist deutlich.

**So antwortet das Modell:** in festem JSON, in dieser Reihenfolge: Beobachtung → **Bildzustand** (normal, kein Teil, falsches Teil, mehrere Teile, zu dunkel, zu hell, unscharf/verdeckt, sonstiges) → Entscheidung → **Meldung für den Bediener**. Ist der Bildzustand nicht „normal“, ist das Ergebnis immer niO. Die Meldung wird zuletzt geschrieben und ändert die Entscheidung nicht. Die Sicherheit stammt aus den Token-Wahrscheinlichkeiten des Modells (falls der Server sie liefert), nicht aus einer Selbsteinschätzung. Das Modell merkt sich zwischen zwei Prüfungen nichts: Beschreibung, Frage und Beispielbilder werden jedes Mal mitgeschickt. Ist der Server nicht erreichbar, lautet das Ergebnis niO mit Hinweis.

## Technik

- SwiftUI-App für iOS 17 und neuer, getestet wird auf einem iPhone 16 Pro.
- Das Xcode-Projekt wird mit [XcodeGen](https://github.com/yonaskolb/XcodeGen) aus `project.yml` erzeugt. Deshalb liegt keine `.xcodeproj`-Datei im Repo.
- Bewertung (ab 0.4): Anomalie-Erkennung nach Bildbereichen. Die ROI wird in 3×3 Felder geteilt. Für die ganze ROI und jedes Feld berechnet Apples Vision-Framework einen Merkmalsvektor (Feature Print). Jedes Feld wird mit demselben Feld aller iO-Teile verglichen und auf die typische iO-Streuung normiert. Das auffälligste Feld bestimmt den Abweichungswert. Die Schwelle legt die App per Kreuzvalidierung so fest, dass sich die angelernten iO- und niO-Teile am besten trennen. Ohne niO-Teile gilt: Schwelle = größte iO-Abweichung × Toleranz. Alles läuft auf dem iPhone, ohne Internet.
- Klassifizierung (ab 0.5): Create ML `MLImageClassifier` direkt auf dem iPhone, Transfer Learning mit Scene Print (Revision 2) und logistischer Regression, Augmentation über `ImageAugmentationOptions`. Das Modell wird auf dem Gerät kompiliert und über Vision/Core ML ausgeführt.
- Anomalie fein (ab 0.11): PatchCore-Prinzip. WideResNet-50-2 (ImageNet), Schichten 2 und 3, 3×3-gemittelt und per fester Zufallsprojektion auf 256 Kanäle reduziert, als Core ML auf dem iPhone (Umwandlung: `Model/convert_backbone.py`, Workflow „Bildnetz umwandeln“, Release `modell-v1`). Alle Stellen der iO-Teile bilden die Speicherbank (höchstens 60 000, sonst gleichmäßig ausgedünnt). Jede Prüfstelle bekommt den Abstand zur nächsten Bankstelle; die geglättete Karte ist die Heatmap, ihr Maximum der Abweichungswert.
- Flächen-Regel (ab 0.14): Stellen-Schwelle = 99,9-%-Quantil aller iO-Stellen (Leave-one-out) × Faktor (Standard 1,1); niO ab einer zusammenhängenden auffälligen Fläche (Standard 0,2 % der ROI). Im MVTec-Vergleich (20 iO-Bilder, 56 × 56) 3,8 % Fehlalarme bei 82 % erkannten Fehlern.
- Positionsnachführung: normierte Kreuzkorrelation (NCC) der Referenz-ROI bzw. des Merkmals im verkleinerten Graustufenbild innerhalb des Suchbereichs, mit grober und feiner Winkelsuche bei eingeschalteter Drehung.
- KI-Sprachmodell: OpenAI-kompatible Schnittstelle `/v1/chat/completions` mit JSON-Schema (`response_format`), Temperatur 0, Logprobs für die Sicherheit.
- Vergleichstest: Swift-Paket in `Benchmark/` mit demselben Prüfcode wie die App (`PruefKamera/Core`), Workflow „Vergleichstest MVTec AD“. Mittlerer AUROC über 15 Kategorien: Anomalie fein 97,4 % (alle iO-Bilder) bzw. 96,2 % (20 iO-Bilder), PatchCore 99,2 %.
- Der Build läuft über `.github/workflows/build.yml` bei jedem Push auf `main`.

## Bericht und Export

Unter Einstellungen → **Bericht und Export** wählst du den Zeitraum (alles, heute, 7 Tage oder von/bis) und ob nur niO-Prüfungen berücksichtigt werden. Beides gilt für das aktive Programm.

- **PDF-Prüfbericht:** Statistik mit niO-Quote und Prüfzeit, danach jede niO-Prüfung mit Uhrzeit, Bild und Begründung. Gut zum Weitergeben per Mail oder AirDrop.
- **ZIP-Export:** eine ZIP-Datei mit den angelernten Bildern (nach Klasse sortiert), allen Einstellungen, dem Trainingsbericht, der Lernqualität, der ROI und der Historie mit Bewertungen (`historie.csv` plus Bilder und Heatmaps, beim KI-Sprachmodell mit Begründung, Bildzustand und Meldung). Teilen kannst du sie per AirDrop, Mail oder über die Dateien-App.
