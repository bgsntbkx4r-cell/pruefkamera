# Vergleichstest MVTec AD: PrüfKamera gegen PatchCore

Stand 18.12.2026. Gerechnet auf einem Cloud-Mac mit demselben Prüfcode wie die App (`PruefKamera/Core`).

**Kennzahl Bild-AUROC:** Wahrscheinlichkeit, dass ein Fehlerteil einen höheren Fehlerwert bekommt als ein Gutteil. 100 % = perfekte Trennung, 50 % = Zufall. Mit dieser Zahl wird auch PatchCore bewertet.

| Kategorie | Anomalie (20 iO) | Anomalie (alle iO) | Klassifizierung (trainiert) | Anomalie fein (20 iO) | Anomalie fein (alle iO) |
|---|---:|---:|---:|---:|---:|
| Flasche (bottle) | 98,7 % | 99,2 % | 99,9 % | 100,0 % | **100,0 %** |
| Kabel (cable) | 87,7 % | 92,7 % | 92,0 % | 92,9 % | **98,7 %** |
| Kapsel (capsule) | 84,0 % | 91,7 % | 91,6 % | 89,9 % | **96,1 %** |
| Teppich (carpet) | 88,2 % | 92,6 % | 99,7 % | 99,4 % | **99,8 %** |
| Gitter (grid) | 65,9 % | 81,5 % | 97,2 % | 81,5 % | **96,3 %** |
| Haselnuss (hazelnut) | 86,6 % | 96,9 % | 99,8 % | 99,2 % | **100,0 %** |
| Leder (leather) | 97,7 % | 98,0 % | 99,9 % | 100,0 % | **100,0 %** |
| Mutter (metal_nut) | 90,8 % | 94,6 % | 97,2 % | 98,8 % | **99,5 %** |
| Tablette (pill) | 82,7 % | 85,5 % | 79,4 % | 92,0 % | **94,1 %** |
| Schraube (screw) | 60,1 % | 73,9 % | 97,8 % | 59,8 % | **90,4 %** |
| Fliese (tile) | 97,2 % | 98,2 % | 99,4 % | 100,0 % | **100,0 %** |
| Zahnbürste (toothbrush) | 94,4 % | 93,9 % | 91,9 % | 93,3 % | **90,8 %** |
| Transistor (transistor) | 90,9 % | 91,9 % | 94,6 % | 99,1 % | **99,8 %** |
| Holz (wood) | 98,8 % | 99,2 % | 100,0 % | 99,2 % | **98,8 %** |
| Reißverschluss (zipper) | 90,3 % | 94,1 % | 98,6 % | 95,0 % | **96,8 %** |
| **Mittelwert** | **87,6 %** | **92,3 %** | **95,9 %** | **93,3 %** | **97,4 %** |

**Referenz PatchCore** (WideResNet-50, alle iO-Bilder, offizielles Repository amazon-science/patchcore-inspection): **99,2 %** im Mittel, Ensemble 99,6 %.

## Einordnung

- **Anomalie fein** (neu in 0.11) erreicht mit allen iO-Bildern **97,4 %** und liegt damit 1,8 Prozentpunkte hinter PatchCore. Der Rückstand hat bekannte Gründe: Gemessen wurde mit der kleinsten Auflösung (224 px, 28 × 28 Stellen) und einer zufälligen Auswahl von höchstens 60 000 Bankstellen statt der Coreset-Auswahl von PatchCore. Schwach sind vor allem **Schraube** und **Tablette**, also kleine Fehler auf kleinen, gedrehten Teilen.
- Mit nur **20 iO-Bildern**, dem realistischen Fall an der Anlage, kommt Anomalie fein auf **93,3 %**. Das alte Anomalie-Werkzeug schafft dort 87,6 %.
- **Klassifizierung** (95,9 %) ist nicht direkt vergleichbar: Sie wird mit Fehlerbildern trainiert (3-fache Kreuzvalidierung auf den Testbildern, dieselben Fehlerarten). Sie zeigt aber, dass das trainierte Werkzeug bekannte Fehler gut trennt.
- **Genauigkeit mit Standardschwelle** (ohne angelernte niO-Teile, Schwelle = größte iO-Abweichung × 1,2), Mittel: Anomalie 50,9 %, Anomalie fein 67,0 %. Die Klassifizierung trifft mit ihrer eigenen Entscheidung im Mittel 90,5 %. Die Standardschwelle ist für viele Kategorien zu großzügig. In der App legen deshalb angelernte niO-Teile die Schwelle fest.

## Was der Test nicht zeigt

Bewertet wird das ganze Bild ohne ROI, mit dem Licht und der Kamera von MVTec. Der Test mit eigenen Teilen an der Anlage bleibt der entscheidende Nachweis.

## Datensatz

MVTec AD (Bergmann et al., IJCV 2021), Lizenz CC BY-NC-SA 4.0, nur nicht-kommerzielle Nutzung. Bezogen als öffentliche Kopie von Hugging Face (`foersben/mvtec-ad`). Alle 5354 Bildanzahlen stimmen mit den offiziellen Zahlen überein.
