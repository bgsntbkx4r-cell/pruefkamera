"""Lädt MVTec AD aus einer öffentlichen Kopie auf Hugging Face (Lizenz CC BY-NC-SA 4.0).

Bevorzugt eine Kopie des Original-Archivs (Prüfung über die offizielle SHA-256-Prüfsumme),
sonst eine Kopie mit der Original-Ordnerstruktur. Danach werden die Bildanzahlen
mit den offiziellen Zahlen verglichen.

Aufruf: python3 fetch_mvtec.py <Zielordner>
"""

import hashlib
import os
import re
import shutil
import sys
import tarfile

from huggingface_hub import HfApi, hf_hub_download, snapshot_download

OFFICIAL_SHA256 = "cf4313b13603bec67abb49ca959488f7eedce2a9f7795ec54446c649ac98cd3d"

# Offizielle Anzahl Bilder je Kategorie: (train/good, test gesamt)
EXPECTED = {
    "bottle": (209, 83), "cable": (224, 150), "capsule": (219, 132), "carpet": (280, 117),
    "grid": (264, 78), "hazelnut": (391, 110), "leather": (245, 124), "metal_nut": (220, 115),
    "pill": (267, 167), "screw": (320, 160), "tile": (230, 117), "toothbrush": (60, 42),
    "transistor": (213, 100), "wood": (247, 79), "zipper": (240, 151),
}
CATS = "|".join(EXPECTED)
LAYOUT = re.compile(rf"(?:^|.*/)({CATS})/(train|test)/([a-z_]+)/([^/]+\.png)$")

PREFERRED = [
    "OctorVX/mvtec-ad", "foersben/mvtec-ad", "introvoyz041/mvtec-ad", "Voxel51/mvtec-ad",
]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def candidates(api):
    seen = list(PREFERRED)
    try:
        for d in api.list_datasets(search="mvtec", limit=60):
            if d.id not in seen:
                seen.append(d.id)
    except Exception as e:  # noqa: BLE001
        print("Suche fehlgeschlagen:", e)
    return seen


def try_archive(api, repo, files, target):
    for name in files:
        if name.endswith("mvtec_anomaly_detection.tar.xz"):
            print(f"{repo}: Original-Archiv gefunden ({name}), lade …", flush=True)
            path = hf_hub_download(repo, name, repo_type="dataset", local_dir=target + "_raw")
            digest = sha256(path)
            if digest != OFFICIAL_SHA256:
                print(f"{repo}: Prüfsumme passt nicht ({digest}), verworfen")
                return False
            print("Prüfsumme stimmt mit dem Original überein.", flush=True)
            with tarfile.open(path) as tar:
                try:
                    tar.extractall(target, filter="data")
                except TypeError:
                    tar.extractall(target)
            shutil.rmtree(target + "_raw", ignore_errors=True)
            return True
    return False


def try_layout(api, repo, files, target):
    matches = [(f, LAYOUT.match(f)) for f in files]
    matches = [(f, m) for f, m in matches if m]
    if len(matches) < 5000:
        return False
    print(f"{repo}: Ordnerstruktur mit {len(matches)} Bildern gefunden, lade …", flush=True)
    local = snapshot_download(repo, repo_type="dataset", allow_patterns=[f for f, _ in matches],
                              max_workers=16, local_dir=target + "_raw")
    for name, m in matches:
        cat, split, kind, fname = m.groups()
        dest = os.path.join(target, cat, split, kind, fname)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.move(os.path.join(local, name), dest)
    shutil.rmtree(target + "_raw", ignore_errors=True)
    return True


def verify(target):
    ok = True
    for cat, (train, test) in EXPECTED.items():
        tdir = os.path.join(target, cat, "train", "good")
        n_train = len([f for f in os.listdir(tdir) if f.endswith(".png")]) if os.path.isdir(tdir) else 0
        n_test = 0
        tr = os.path.join(target, cat, "test")
        if os.path.isdir(tr):
            for kind in os.listdir(tr):
                n_test += len([f for f in os.listdir(os.path.join(tr, kind)) if f.endswith(".png")])
        status = "ok" if (n_train, n_test) == (train, test) else "ABWEICHUNG"
        if status != "ok":
            ok = False
        print(f"  {cat:12s} train {n_train:4d}/{train:4d}  test {n_test:4d}/{test:4d}  {status}")
    return ok


def normalize(target):
    """Wandelt alle Bilder in 8-Bit-RGB-PNG um (einheitliches Format für Vision und Create ML)
    und gibt die vorgefundenen Formate je Kategorie aus."""
    from PIL import Image

    for cat in EXPECTED:
        modes = {}
        for dirpath, _, files in os.walk(os.path.join(target, cat)):
            if "ground_truth" in dirpath:
                continue
            for f in files:
                if not f.endswith(".png"):
                    continue
                path = os.path.join(dirpath, f)
                with Image.open(path) as im:
                    key = f"{im.mode} {im.size[0]}x{im.size[1]} {im.info.get('bits', '')}".strip()
                    modes[key] = modes.get(key, 0) + 1
                    rgb = im.convert("RGB")
                rgb.save(path, format="PNG")
        print(f"  {cat:12s} Formate vorher: {modes}", flush=True)


def main():
    target = sys.argv[1]
    os.makedirs(target, exist_ok=True)
    api = HfApi()
    for repo in candidates(api):
        try:
            info = api.dataset_info(repo)
            if getattr(info, "gated", False):
                print(f"{repo}: zugangsbeschränkt, übersprungen")
                continue
            files = api.list_repo_files(repo, repo_type="dataset")
        except Exception as e:  # noqa: BLE001
            print(f"{repo}: nicht lesbar ({e})")
            continue
        print(f"{repo}: {len(files)} Dateien, z. B. {files[:5]}")
        try:
            if try_archive(api, repo, files, target) or try_layout(api, repo, files, target):
                print(f"Quelle: https://huggingface.co/datasets/{repo}")
                # Archiv entpackt meist in einen Unterordner; diesen ggf. nach oben holen.
                for sub in os.listdir(target):
                    p = os.path.join(target, sub)
                    if os.path.isdir(p) and sub not in EXPECTED and os.path.isdir(os.path.join(p, "bottle")):
                        for item in os.listdir(p):
                            shutil.move(os.path.join(p, item), target)
                if verify(target):
                    print("Alle Bildanzahlen stimmen mit dem Original überein.")
                    normalize(target)
                    return 0
                print("Bildanzahlen weichen ab, versuche nächste Quelle.")
                shutil.rmtree(target)
                os.makedirs(target)
        except Exception as e:  # noqa: BLE001
            print(f"{repo}: Fehler beim Laden ({e})")
    print("Keine passende Kopie gefunden.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
