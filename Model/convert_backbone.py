"""Wandelt das Bildnetz für „Anomalie fein“ nach Core ML um (PatchCore-Prinzip).

WideResNet-50-2 (ImageNet, torchvision, BSD-Lizenz), Merkmale aus layer2 und layer3
(Schrittweite 8), lokal gemittelt (3×3), zusammengefügt und per fester Zufallsprojektion
auf 256 Kanäle reduziert. Ausgabe „features“: 1 × 256 × (H/8) × (W/8).

Eingang „image“: RGB-Bild, quadratisch, wahlweise 224, 320, 448, 640 oder 800 Pixel
→ Merkmalsraster 28, 40, 56, 80 oder 100 Stellen je Seite.

Aufruf: python3 convert_backbone.py <Ausgabe.mlpackage>
"""

import sys

import coremltools as ct
import numpy as np
import torch
import torch.nn.functional as F
import torchvision

OUT_CHANNELS = 256
SIZES = [224, 320, 448, 640, 800]


class Backbone(torch.nn.Module):
    def __init__(self):
        super().__init__()
        m = torchvision.models.wide_resnet50_2(weights=torchvision.models.Wide_ResNet50_2_Weights.IMAGENET1K_V1)
        self.stem = torch.nn.Sequential(m.conv1, m.bn1, m.relu, m.maxpool)
        self.layer1, self.layer2, self.layer3 = m.layer1, m.layer2, m.layer3
        self.pool = torch.nn.AvgPool2d(3, stride=1, padding=1)
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
        g = torch.Generator().manual_seed(1234)
        proj = torch.randn(OUT_CHANNELS, 512 + 1024, generator=g) / np.sqrt(OUT_CHANNELS)
        self.project = torch.nn.Conv2d(512 + 1024, OUT_CHANNELS, 1, bias=False)
        self.project.weight.data = proj.view(OUT_CHANNELS, 512 + 1024, 1, 1)

    def forward(self, image):
        x = (image / 255.0 - self.mean) / self.std
        f2 = self.layer2(self.layer1(self.stem(x)))
        f3 = self.layer3(f2)
        # layer3 hat genau die halbe Auflösung von layer2 (alle Größen sind Vielfache von 16).
        f3 = F.interpolate(f3, scale_factor=2.0, mode="bilinear", align_corners=False)
        f = torch.cat([self.pool(f2), self.pool(f3)], dim=1)
        return self.project(f)


def main():
    out = sys.argv[1]
    model = Backbone().eval()
    example = torch.rand(1, 3, 448, 448) * 255
    traced = torch.jit.trace(model, example)
    shapes = ct.EnumeratedShapes(shapes=[[1, 3, s, s] for s in SIZES], default=[1, 3, 448, 448])
    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=shapes, color_layout=ct.colorlayout.RGB, scale=1.0)],
        outputs=[ct.TensorType(name="features")],
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
    )
    mlmodel.short_description = "PrüfKamera: Merkmale je Bildstelle (WideResNet-50-2 layer2+3, 256 Kanäle)"
    mlmodel.save(out)
    print("gespeichert:", out)

    # Kurzer Selbsttest auf macOS: Ausgabeform für jede Eingangsgröße.
    if sys.platform == "darwin":
        from PIL import Image
        for s in SIZES:
            img = Image.fromarray((np.random.rand(s, s, 3) * 255).astype("uint8"))
            res = mlmodel.predict({"image": img})["features"]
            print(f"  {s}px → {res.shape}")


if __name__ == "__main__":
    main()
