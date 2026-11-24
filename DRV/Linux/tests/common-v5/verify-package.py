#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Verify the complete public artifact without executing tests or using a network."""
from pathlib import Path
import hashlib
import sys

root = Path(__file__).resolve().parent
expected = {}
for line in (root / 'SHA256SUMS').read_text().splitlines():
    digest, name = line.split('  ', 1)
    path = Path(name)
    if path.is_absolute() or '..' in path.parts or name in expected:
        sys.exit('Invalid checksum entry: ' + name)
    expected[name] = digest
actual = {str(p.relative_to(root)) for p in root.rglob('*')
          if p.is_file() and p.name != 'SHA256SUMS' and '__pycache__' not in p.parts}
if actual != set(expected):
    sys.exit('Package file list differs: ' + str(actual ^ set(expected)))
for name, digest in expected.items():
    path = root / name
    if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        sys.exit('Checksum mismatch: ' + name)
print('PASS: public package SHA256SUMS,', len(expected), 'files')
