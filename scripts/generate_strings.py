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
# Explicit app-locale lookup for UI that cannot rely on the host/system bundle.
def swift_string(value):
    return json.dumps(value, ensure_ascii=False)
swift = ["// Generated from scripts/localizations.tsv. Do not edit by hand.",
         "import Foundation", "", "enum SpectorCopy {",
         "    static func text(_ key: String, locale: Locale) -> String {",
         "        text(key, language: locale.identifier)",
         "    }", "",
         "    static func text(_ key: String, language: String) -> String {",
         "        let prefix = String(language.lowercased().prefix(2))",
         '        let dictionary = translations[prefix] ?? translations["en"] ?? [:]',
         '        return dictionary[key] ?? translations["en"]?[key] ?? dictionary["common.error"] ?? "Something went wrong"',
         "    }", "",
         "    private static let translations: [String: [String: String]] = ["]
for column,lang in enumerate(('en','ru','ar'),1):
    swift.append(f"        {swift_string(lang)}: [")
    for row in rows:
        swift.append(f"            {swift_string(row[0])}: {swift_string(row[column])},")
    swift.append("        ],")
swift.extend(["    ]", "}", ""])
(root/'Spector/Core/SpectorCopy.swift').write_text("\n".join(swift))
print(f'{len(rows)} keys in each of 3 languages + explicit Swift lookup')
