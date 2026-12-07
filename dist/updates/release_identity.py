#!/usr/bin/env python3
"""Reject inconsistent, reused or non-increasing stable release identities."""
import argparse
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET


def validate(version, build, previous=None, previous_appcast=None):
    if not re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', version):
        raise ValueError('Use canonical X.Y.Z stable versions')
    values = [int(value) for value in version.split('.')]
    if not str(build).isdigit() or not 0 < int(build) < 65535 or any(value >= 65535 for value in values):
        raise ValueError('Version/build must fit .NET assembly version limits')
    if previous:
        tag = previous.get('tag_name', '')
        if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag) or tuple(values) <= tuple(map(int, tag[1:].split('.'))):
            raise ValueError('Release version must be newer than the current latest stable release')
    if previous_appcast:
        items = ET.parse(previous_appcast).findall('channel/item')
        versions = []
        namespace = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
        for item in items:
            enclosure = item.find('enclosure')
            value = item.findtext(namespace+'version') or (enclosure.get(namespace+'version') if enclosure is not None else None)
            if not value or not value.isdigit():
                raise ValueError('Previous Sparkle build is invalid')
            versions.append(int(value))
        if not versions or int(build) <= max(versions):
            raise ValueError('Build must be newer than the previous Sparkle build')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True)
    parser.add_argument('--build', required=True)
    parser.add_argument('--previous-json', type=Path)
    parser.add_argument('--previous-appcast', type=Path)
    args = parser.parse_args()
    previous = json.loads(args.previous_json.read_text()) if args.previous_json else None
    validate(args.version, args.build, previous, args.previous_appcast)
