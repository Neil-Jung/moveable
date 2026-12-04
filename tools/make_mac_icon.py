"""packaging/macos/AppIcon.icns 생성.

랜딩페이지 로고와 같은 디자인: 남색(ink) 둥근 사각형 위에 크림색 4방향 화살표.
macOS 아이콘 격자(1024 캔버스, 824 본체, 아래쪽 그림자)를 따른다.
python3 tools/make_mac_icon.py   (Pillow 와 macOS iconutil 필요)
"""
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SS = 2  # 크게 그린 뒤 축소해 가장자리를 부드럽게
S = 1024 * SS
BODY, RADIUS = 824 * SS, 185 * SS
OFF = (S - BODY) // 2

# 랜딩페이지 favicon 의 화살표 (64 단위 좌표)
GLYPH = [(32, 9), (40, 19), (35, 19), (35, 29), (45, 29), (45, 24), (55, 32), (45, 40), (45, 35),
         (35, 35), (35, 45), (40, 45), (32, 55), (24, 45), (29, 45), (29, 35), (19, 35), (19, 40),
         (9, 32), (19, 24), (19, 29), (29, 29), (29, 19), (24, 19)]


def render() -> Image.Image:
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # 그림자
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [OFF, OFF + 12 * SS, OFF + BODY, OFF + BODY + 12 * SS], RADIUS, fill=(0, 0, 0, 90))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(14 * SS)))

    # 본체: 위가 조금 밝은 남색 그라데이션
    top, bottom = (52, 64, 92), (27, 34, 51)
    grad = Image.new("RGBA", (1, BODY))
    for y in range(BODY):
        t = y / (BODY - 1)
        grad.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    grad = grad.resize((BODY, BODY))
    mask = Image.new("L", (BODY, BODY), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, BODY - 1, BODY - 1], RADIUS, fill=255)
    img.paste(grad, (OFF, OFF), mask)

    # 윗면 얇은 하이라이트
    hl = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(hl).rounded_rectangle([OFF, OFF, OFF + BODY - 1, OFF + BODY - 1], RADIUS,
                                         outline=(255, 255, 255, 34), width=3 * SS)
    img.alpha_composite(hl)

    # 화살표
    scale = 500 * SS / 46  # 글리프 폭(9..55 = 46) → 500px
    pts = [(S / 2 + (x - 32) * scale, S / 2 + (y - 32) * scale) for x, y in GLYPH]
    ImageDraw.Draw(img).polygon(pts, fill=(253, 252, 248, 255))

    return img.resize((1024, 1024), Image.LANCZOS)


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    big = render()
    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            big.resize((size, size), Image.LANCZOS).save(iconset / f"icon_{size}x{size}.png")
            big.resize((size * 2, size * 2), Image.LANCZOS).save(iconset / f"icon_{size}x{size}@2x.png")
        out = root / "packaging" / "macos" / "AppIcon.icns"
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out)], check=True)
    big.save(root / "docs" / "icon.png")
    print(out)


if __name__ == "__main__":
    main()
