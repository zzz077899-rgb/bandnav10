#!/usr/bin/env python3
"""Stops a band app that is too big or signed with another key from being shipped.

    python3 band-app/scripts/check_rpk.py ios/Resources/navil.rpk

Without band-app/sign/ the toolkit silently signs with its own public key. The band then sees a
different developer, so that is an error here.
"""
import hashlib
import re
import struct
import sys
from pathlib import Path

CERT_MD5 = 'c6c7a06eb0dd0545f61f1f19746447b9'
MAX_BYTES = 90_000

data = Path(sys.argv[1]).read_bytes()
certs = set()
for match in re.finditer(rb'\x30\x82', data):
    at = match.start()
    der = data[at:at + struct.unpack('>H', data[at + 2:at + 4])[0] + 4]
    certs.add(hashlib.md5(der).hexdigest())
if CERT_MD5 not in certs:
    sys.exit('Signed with another key. Put the project key in band-app/sign/release/ and build again.')
if len(data) > MAX_BYTES:
    sys.exit(f'{len(data)} bytes, over the {MAX_BYTES} limit.')
print(f'OK: {len(data)} bytes, project key')
