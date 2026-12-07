#!/usr/bin/env python3
"""Verify Sparkle's generated archive signature against the key embedded in the app."""
import base64
from pathlib import Path
import sys
import xml.etree.ElementTree as ET
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def verify(feed, directory, public_key):
    key = Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key, validate=True))
    items = ET.parse(feed).findall('channel/item/enclosure')
    if not items:
        raise ValueError('No signed update entries')
    for item in items:
        archive = directory / item.attrib['url'].rsplit('/', 1)[-1]
        data = archive.read_bytes()
        if len(data) != int(item.attrib['length']):
            raise ValueError('Archive length mismatch')
        key.verify(base64.b64decode(item.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'], validate=True), data)


if __name__ == '__main__':
    verify(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
