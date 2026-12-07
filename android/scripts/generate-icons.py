#!/usr/bin/env python3
"""Adapt the canonical Apple/Ion vector artwork to Android resource containers."""
from pathlib import Path
import xml.etree.ElementTree as ET
from xml.sax.saxutils import quoteattr

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'images/Ghostty.icon/Assets/ion-logo.svg'
OUT = ROOT / 'android/app/build/generated/ion-icons/res'
ANDROID = 'http://schemas.android.com/apk/res/android'
svg = ET.parse(SOURCE).getroot()
assert svg.get('viewBox') == '0 0 1024 1024'

def paths(monochrome=False):
    result = []
    for element in svg:
        tag = element.tag.rsplit('}', 1)[-1]
        color = '#FFFFFF' if monochrome else element.attrib['fill']
        if tag == 'path':
            path = element.attrib['d']
        elif tag == 'rect':
            x, y, w, h, radius = [float(element.get(k, '0')) for k in ['x', 'y', 'width', 'height', 'rx']]
            # Preserve the rounded cursor bar exactly, without rasterizing or redrawing the logo.
            path = f'M{x+radius},{y} H{x+w-radius} A{radius},{radius} 0,0 1,{x+w},{y+radius} V{y+h-radius} A{radius},{radius} 0,0 1,{x+w-radius},{y+h} H{x+radius} A{radius},{radius} 0,0 1,{x},{y+h-radius} V{y+radius} A{radius},{radius} 0,0 1,{x+radius},{y} Z'
        else:
            raise ValueError(f'Unsupported canonical SVG element: {tag}')
        result.append(f'    <path android:fillColor={quoteattr(color)} android:pathData={quoteattr(path)}/>')
    return '\n'.join(result)

def vector(size, viewport, body):
    return f'<vector xmlns:android="{ANDROID}" android:width="{size}dp" android:height="{size}dp" android:viewportWidth="{viewport}" android:viewportHeight="{viewport}">\n{body}\n</vector>\n'

def write(path, text):
    file = OUT / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text('<?xml version="1.0" encoding="utf-8"?>\n<!-- Generated from images/Ghostty.icon/Assets/ion-logo.svg. -->\n' + text)

# Android masks the central 72/108 dp. A 1536 viewport preserves the artwork's
# original 1024 canvas within that visible area, with safe margins on every mask.
write('drawable/ic_launcher_foreground.xml', vector(108, 1536, '<group android:translateX="256" android:translateY="256">\n' + paths() + '\n</group>'))
write('drawable/ic_launcher_monochrome.xml', vector(108, 1536, '<group android:translateX="256" android:translateY="256">\n' + paths(True) + '\n</group>'))
write('drawable/ic_ion_notification.xml', vector(24, 1024, '<group android:pivotX="512" android:pivotY="512" android:scaleX="1.7" android:scaleY="1.7">\n' + paths(True) + '\n</group>'))
write('values/ion_icon_colors.xml', '<resources><color name="ion_icon_background">#000000</color></resources>\n')
for name in ['ic_launcher', 'ic_launcher_round']:
    write(f'mipmap-anydpi/{name}.xml', vector(48, 1024, '<path android:fillColor="#000000" android:pathData="M0,0H1024V1024H0Z"/>\n' + paths()))
    for version in [26, 33]:
        mono = '\n    <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>' if version >= 33 else ''
        write(f'mipmap-anydpi-v{version}/{name}.xml', f'<adaptive-icon xmlns:android="{ANDROID}">\n    <background android:drawable="@color/ion_icon_background"/>\n    <foreground android:drawable="@drawable/ic_launcher_foreground"/>{mono}\n</adaptive-icon>\n')
