"""Generate flat macOS fallback icons using Xcode's actual compatibility mask.

Run from any directory: python3 macos/scripts/generate_app_icon.py
Requires Xcode and Pillow. The cross-platform SVG's rounded rectangle is not
used here. The official .icon remains the source of the native macOS icon.
"""

import plistlib
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
DEST = ROOT / "macos/Assets.xcassets/AppIconImage.imageset"

# Loading the compiled asset through AppKit exposes the high-resolution legacy
# renditions that actool doesn't include in its small compatibility ICNS file.
EXPORT = r'''
import AppKit
let bundle = Bundle(path: CommandLine.arguments[1])!
guard let image = bundle.image(forResource: "Ghostty") else {
    fatalError("Xcode did not generate the compatibility icon")
}
let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: CommandLine.arguments[2]))
'''


def main():
    with tempfile.TemporaryDirectory(prefix="ion-app-icon-") as temporary:
        temp = Path(temporary)
        bundle = temp / "IconExport.bundle"
        resources = bundle / "Contents/Resources"
        resources.mkdir(parents=True)
        with (bundle / "Contents/Info.plist").open("wb") as file:
            plistlib.dump({"CFBundleIdentifier": "io.mamahuhu.ion.icon-export",
                          "CFBundlePackageType": "BNDL"}, file)
        subprocess.run([
            "xcrun", "actool", str(ROOT / "images/Ghostty.icon"),
            "--compile", str(resources), "--platform", "macosx",
            "--minimum-deployment-target", "14.0", "--app-icon", "Ghostty",
            "--output-partial-info-plist", str(temp / "icon-info.plist"),
        ], check=True)
        exporter = temp / "export.swift"
        exporter.write_text(EXPORT)
        native_path = temp / "native.png"
        subprocess.run([
            "swift", "-module-cache-path", str(temp / "module-cache"),
            str(exporter), str(bundle), str(native_path),
        ], check=True)
        native = Image.open(native_path).convert("RGBA")
        alpha = native.getchannel("A")
        # The opaque body bounds define Apple's legacy artwork scale/inset.
        # The full alpha retains Apple's contour, antialiasing and shadow.
        bounds = alpha.point(lambda value: 255 if value >= 254 else 0).getbbox()
        assert bounds and bounds[0] > 0 and bounds[1] > 0, bounds
        left, top, right, bottom = bounds
        assert right - left == bottom - top, bounds
        icon = Image.new("RGBA", native.size, (0, 0, 0, 0))
        icon.putalpha(alpha)
        logo = Image.open(ROOT / "images/Ghostty.icon/Assets/ion-logo.png").convert("RGBA")
        logo = logo.resize((right - left, bottom - top), Image.Resampling.LANCZOS)
        icon.alpha_composite(logo, (left, top))
        for size, name in [
            (256, "macOS-AppIcon-256px-128pt@2x.png"),
            (512, "macOS-AppIcon-512px.png"),
            (1024, "macOS-AppIcon-1024px.png"),
        ]:
            icon.resize((size, size), Image.Resampling.LANCZOS).save(DEST / name)
        print(f"Exported macOS fallback icons; Apple body bounds: {bounds}")


if __name__ == "__main__":
    main()
