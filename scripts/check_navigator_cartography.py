#!/usr/bin/env python3
"""Check the Navigator dataset against the signed style inventory. No network.
With --swift, execute the Foundation-only app worker on temporary fixtures.
"""
import argparse
import hashlib
import json
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "Spector"
VISION = ROOT / "Resources/SpectorVision"
ASSET = ROOT / "Resources/Assets.xcassets/SpectorNavigatorMap.dataset"


def read(path):
    return json.loads(path.read_bytes())


def checked(folder, manifest):
    for name, digest in manifest["files"].items():
        assert hashlib.sha256((folder / name).read_bytes()).hexdigest() == digest, name


def variants():
    display = read(VISION / "display.json")
    extra = VISION / "extension"
    manifest = read(extra / "extension.json")
    assert manifest["display_sha256"] == hashlib.sha256((VISION / "display.json").read_bytes()).hexdigest()
    checked(VISION, display)
    checked(extra, manifest)
    for name, digest in sorted(display["files"].items()):
        path = VISION / name
        region = path.parent.name
        base = read(path)
        yield Path("base") / region / path.name, base
        if region not in manifest["regions"]:
            continue
        detail = read(extra / manifest["regions"][region])
        profile = detail["profiles"][path.name]
        assert profile["base_sha256"] == digest
        layers = {layer["id"]: layer for layer in base["layers"]}
        if path.name.startswith("drive-"):
            layers.pop("overture-labels", None)
        layers.update(profile["changed"])
        assert set(layers) == set(profile["order"])
        result = dict(base, sources=dict(base["sources"]), layers=[layers[key] for key in profile["order"]])
        if "footprints" in detail:
            result["sources"]["spector-footprints-v1"] = detail["footprints"]
        yield Path("detail") / region / path.name, result


def expected(style, filename, recipe):
    processed = set()
    output = json.loads(json.dumps(style))
    night = int(filename.name.endswith("-dark.json"))
    city = filename.parent.name != "sa-national"
    modes = {None: True, "city": city, "drive": filename.name.startswith("drive-")}

    def resolve(value):
        if isinstance(value, list):
            return [resolve(item) for item in value]
        if isinstance(value, str) and value.startswith("$"):
            return recipe["palette"][value[1:]][night]
        return value

    for layer in output["layers"]:
        family = re.sub(r"-z-?\d+$", "", layer["id"])
        for rule in recipe["rules"]:
            if family not in rule["ids"] or not modes[rule.get("mode")]:
                continue
            assert rule["type"] == layer["type"], family
            processed.add(family)
            for section in ("paint", "layout"):
                if section in rule:
                    layer.setdefault(section, {}).update({k: resolve(v) for k, v in rule[section].items()})
        if layer.get("source-layer") == "overture_places" and layer["type"] == "symbol":
            field = layer["layout"]["text-field"]
            if field[0] == "coalesce" and field[1] in (["get", "name_en"], ["get", "name_ar"]):
                layer["layout"]["text-field"] = [
                    "let", "title", ["to-string", field], "arabic", field[1][1] == "name_ar", recipe["pairedLabel"]
                ]
    assert {"background", "settlement-labels"} <= processed
    if city:
        assert {"road-labels", "road-major", "road-minor", "buildings", "house-numbers"} <= processed
    else:
        assert {"highway-labels", "major", "minor", "towns"} <= processed
    return output


# Extract the production worker, not a Swift reimplementation of it.
HARNESS = """
extension NavigatorCartography {
    func checkBounds(empty: Bool = false) {
        precondition(recent.count <= 4)
        precondition(recent.reduce(0, { $0 + $1.cost }) <= budget)
        if empty { precondition(recent.isEmpty) }
    }
}

@main struct Check {
    static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        for arg in CommandLine.arguments.dropFirst(2) {
            let source = URL(fileURLWithPath: arg)
            let filename = source.lastPathComponent
            let national = source.deletingLastPathComponent().lastPathComponent == "sa-national"
            let worker = NavigatorCartography.shared
            let url = try await worker.prepare(source, recipe: data, dark: filename.hasSuffix("-dark.json"),
                                               driving: filename.hasPrefix("drive-"), overview: national)
            precondition(url != source && url.lastPathComponent == filename)
            await worker.checkBounds()
            if arg == CommandLine.arguments[2] {
                let original = try Data(contentsOf: source)
                let expected = try Data(contentsOf: url)
                let night = filename.hasSuffix("-dark.json")
                let drive = filename.hasPrefix("drive-")
                func reload() async throws {
                    let next = try await worker.prepare(source, recipe: data, dark: night,
                                                        driving: drive, overview: national)
                    let actual = try Data(contentsOf: next)
                    precondition(next == url && actual == expected)
                }
                // A clean hit must not replace the file underneath a live map.
                let marker = Date(timeIntervalSince1970: 1_600_000_000)
                let fm = FileManager.default
                try fm.setAttributes([.modificationDate: marker], ofItemAtPath: url.path)
                try await reload()
                let attrs = try fm.attributesOfItem(atPath: url.path)
                precondition((attrs[.modificationDate] as? Date) == marker)
                try Data("broken".utf8).write(to: url)
                try await reload()
                try fm.removeItem(at: url)
                try await reload()
                do {
                    _ = try await worker.prepare(source, recipe: Data("{}".utf8), dark: night,
                                                 driving: drive, overview: national)
                    fatalError("Accepted an invalid recipe")
                } catch AtlasFailure.style {}
                // Reinstallation can replace content without changing the URL
                // or byte count. Exercise this only on the temporary fixture.
                var changed = try JSONSerialization.jsonObject(with: original) as! [String: Any]
                changed["version"] = 7
                var bytes = try JSONSerialization.data(withJSONObject: changed)
                if bytes.count < original.count {
                    bytes.append(Data(repeating: 32, count: original.count - bytes.count))
                }
                try bytes.write(to: source, options: .atomic)
                do {
                    _ = try await worker.prepare(source, recipe: data, dark: night,
                                                 driving: drive, overview: national)
                    fatalError("Reused invalid input at the same URL")
                } catch AtlasFailure.style {}
                try original.write(to: source, options: .atomic)
                try await reload()
                await worker.purge()
                await worker.checkBounds(empty: true)
                try await reload()
            }
        }
    }
}
"""


def execute_swift(folder, asset, fixtures):
    text = (ROOT / "Features/SpectorAtlasBrowser.swift").read_text()
    start = text.index("private actor NavigatorCartography {")
    worker = text[start:text.index("\n}", start) + 2]
    file = folder / "worker.swift"
    file.write_text("import Foundation\nenum AtlasFailure: Error { case style }\n" + worker + "\n" + HARNESS)
    binary = folder / "runner"
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", file, "-o", binary], check=True)
    subprocess.run([binary, asset, *fixtures], check=True)
    for path, (original, target) in fixtures.items():
        assert read(path) == original, path
        assert read(path.parent / "navigator-03" / path.name) == target, path


def verify_glyphs():
    # Check that every declared vector asset has a template in the catalog
    # and that every registered map icon resolves to that same artwork.
    features = (ROOT / "Features/SpectorNativeMap.swift").read_text()
    cards = (ROOT / "Core/AtlasCards.swift").read_text()
    aliases = cards.split("static func mapSymbol(", 1)[1].split("default:", 1)[0]
    symbols = {key: symbol for keys, symbol in re.findall(r'case (.*?): return "([^"]+)"', aliases)
               for key in re.findall(r'"([^"]+)"', keys)}
    decl = features.split("private static let glyphs = [", 1)[1].split("]", 1)[0]
    glyphs = dict(re.findall(r'"([^"]+)": "([^"]+)"', decl))
    extra = features.split("private static let additional = [", 1)[1].split("]", 1)[0]
    sprites = set(read(VISION / "extension/icons/sprite.json")) | set(re.findall(r'"([^"]+)"', extra))
    assert len(glyphs) == len(set(glyphs.values())) == 24
    for sprite in sprites:
        assert symbols[sprite] in glyphs, sprite
    for a, b in [("clinic", "outpatient_care_facility"), ("pharmacy", "pharmacy_and_drug_store"),
                 ("mall", "shopping_mall"), ("electronics", "electronics_store"),
                 ("school", "place_of_learning"), ("bank", "bank_or_credit_union"),
                 ("mosque", "muslim_place_of_worship"), ("fast_food", "fast_food_restaurant")]:
        assert symbols[a] == symbols[b], (a, b)
    paths = set()
    for name in glyphs.values():
        folder = ASSET.parent / ("NavGlyph" + name + ".imageset")
        catalog = read(folder / "Contents.json")
        assert catalog["properties"]["preserves-vector-representation"]
        assert catalog["properties"]["template-rendering-intent"] == "template"
        assert len(catalog["images"]) == 1 and catalog["images"][0]["idiom"] == "universal"
        svg = ET.parse(folder / catalog["images"][0]["filename"]).getroot()
        assert svg.get("viewBox") == "0 0 24 24"
        shape = tuple(path.get("d") for path in svg.findall("{http://www.w3.org/2000/svg}path"))
        assert all(shape) and shape and shape not in paths, name
        paths.add(shape)
    print("Verified", len(paths), "vector templates and", len(sprites), "map icon registrations.")


def main():
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("--swift", action="store_true", help="compile and execute the actual Swift worker")
    args = options.parse_args()
    verify_glyphs()
    contents = read(ASSET / "Contents.json")
    assert len(contents["data"]) == 1 and contents["data"][0]["idiom"] == "universal"
    asset = ASSET / contents["data"][0]["filename"]
    recipe = read(asset)
    assert recipe["version"] == 1
    for pair in recipe["palette"].values():
        assert len(pair) == 2 and all(re.fullmatch("#[0-9A-Fa-f]{6}", value) for value in pair)
    for rule in recipe["rules"]:
        assert set(rule) <= {"ids", "type", "paint", "layout", "mode"}
        assert set(rule.get("layout", {})) <= {
            "text-size", "text-padding", "text-radial-offset", "text-max-angle", "symbol-spacing",
            "icon-image", "icon-optional", "icon-padding", "icon-size", "text-variable-anchor", "text-justify"
        }
        assert not {"line-width", "fill-extrusion-height", "fill-extrusion-base"} & set(rule.get("paint", {}))
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        fixtures = {}
        for name, original in variants():
            path = folder / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(original))
            fixtures[path] = (original, expected(original, name, recipe))
        assert len(fixtures) == 52
        print("Verified style inventory and recipe for", len(fixtures), "variants.")
        if args.swift:
            execute_swift(folder, asset, fixtures)
            print("Verified Swift output, cache limits, hit, purge, recovery, invalid recipe and replaced input.")
        else:
            print("Swift execution skipped. Use --swift on a host with swiftc.")


if __name__ == "__main__":
    main()
