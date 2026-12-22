#!/usr/bin/env python3
"""Validate translation rows and generate shared strings for the app and its extension."""
from pathlib import Path
import json
root = Path(__file__).resolve().parents[1]
rows = [row.split('\t') for row in (root/'scripts/localizations.tsv').read_text().splitlines() if row]
assert all(len(row) == 4 and all(value.strip() for value in row) for row in rows)
assert len({row[0] for row in rows}) == len(rows)
for column, lang in enumerate(('en','ru','ar'),1):
    path = root/f'Spector/Resources/{lang}.lproj/Localizable.strings'
    path.write_text(''.join(f'"{row[0]}" = {json.dumps(row[column],ensure_ascii=False)};\n' for row in rows))
print(f'{len(rows)} keys in each of 3 languages')
