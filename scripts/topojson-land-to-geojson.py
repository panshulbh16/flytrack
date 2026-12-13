#!/usr/bin/env python3
"""Convert the world-atlas land TopoJSON into the GeoJSON the Android map bundles.

Input:  web/share/vendor/world-atlas@2.0.2-land-110m.json (Natural Earth 1:110m land, public domain)
Output: android/app/src/main/assets/map/land-110m.geojson
        ios/FlyTrack/Resources/land-110m.json is the same file: copy it over after a run.

The Android map (feature/map) builds its MapLibre style in code and reads this file through an
asset:// URL, so the map works with no tile server and in airplane mode. Run it again only if the
input changes; the output is committed.

    python3 scripts/topojson-land-to-geojson.py [input] [output]

Only the TopoJSON features world-atlas uses are supported: a quantized topology ("transform"
with delta-encoded arcs) holding Polygon / MultiPolygon geometries.
"""

import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_INPUT = os.path.join(ROOT, "web", "share", "vendor", "world-atlas@2.0.2-land-110m.json")
DEFAULT_OUTPUT = os.path.join(ROOT, "android", "app", "src", "main", "assets", "map", "land-110m.geojson")

# 3 decimals is about 110 m at the equator: far below what a 1:110m outline can show.
DECIMALS = 3


def decode_arcs(topology):
    """Absolute lon/lat for every arc (undoes the quantization and the delta encoding)."""
    transform = topology.get("transform")
    arcs = []
    for arc in topology["arcs"]:
        points = []
        x = y = 0
        for position in arc:
            if transform:
                x += position[0]
                y += position[1]
                lon = x * transform["scale"][0] + transform["translate"][0]
                lat = y * transform["scale"][1] + transform["translate"][1]
            else:
                lon, lat = position[0], position[1]
            points.append([round(lon, DECIMALS), round(lat, DECIMALS)])
        arcs.append(points)
    return arcs


def ring(arc_indexes, arcs):
    """Stitches a ring from arc references; a negative index (~i) means arc i reversed."""
    points = []
    for index in arc_indexes:
        arc = arcs[~index][::-1] if index < 0 else arcs[index]
        # Consecutive arcs share their joining point; keep it once.
        points.extend(arc if not points else arc[1:])
    cleaned = [p for i, p in enumerate(points) if i == 0 or p != points[i - 1]]
    if cleaned and cleaned[0] != cleaned[-1]:
        cleaned.append(cleaned[0])
    return cleaned


def clip(points, edge, keep_below):
    """Cuts a ring (no repeated end point) at the meridian `edge`, keeping one side (Sutherland-Hodgman)."""
    out = []
    for i, b in enumerate(points):
        a = points[i - 1]
        a_in, b_in = ((p[0] <= edge) if keep_below else (p[0] >= edge) for p in (a, b))
        if a_in != b_in:
            t = (edge - a[0]) / (b[0] - a[0])
            out.append([edge, round(a[1] + t * (b[1] - a[1]), DECIMALS)])
        if b_in:
            out.append(b)
    return out


def split_at_date_line(points):
    """The ring as rings that stay within -180..180. Drawn as it is, a ring that jumps from +180 to -180
    (Russia, Fiji, Wrangel Island, Antarctica) puts a band across the whole map."""
    if all(abs(a[0] - b[0]) <= 180 for a, b in zip(points, points[1:])):
        return [points]
    shift, unwrapped = 0, [points[0]]
    for a, b in zip(points, points[1:]):
        shift += 360 if b[0] - a[0] < -180 else -360 if b[0] - a[0] > 180 else 0
        unwrapped.append([b[0] + shift, b[1]])
    if shift:  # It goes round the pole (Antarctica): close it along the bottom of the map.
        unwrapped += [[unwrapped[-1][0], -90], [unwrapped[0][0], -90]]
    else:
        unwrapped.pop()
    pieces = []
    for turn in (-360, 0, 360):
        piece = [[round(lon - turn, DECIMALS), lat] for lon, lat in unwrapped]
        piece = clip(clip(piece, 180, True), -180, False)
        piece = [p for i, p in enumerate(piece) if p != piece[i - 1]]
        if len(piece) >= 3 and len({p[0] for p in piece}) > 1:
            pieces.append(piece + [piece[0]])
    return sorted(pieces, key=len, reverse=True)


def polygons(rings, arcs):
    """One polygon, or several when its outline crosses the date line."""
    outer, *holes = [ring(r, arcs) for r in rings]
    if len(outer) < 4:
        return []
    main, *rest = split_at_date_line(outer)
    # The only hole in this data next to such an outline is the Caspian Sea, in the largest piece.
    return [[main] + [h for h in holes if len(h) >= 4]] + [[r] for r in rest]


def geometry(geom, arcs):
    kind = geom["type"]
    if kind not in ("Polygon", "MultiPolygon"):
        raise ValueError("unsupported geometry type: " + kind)
    parts = [geom["arcs"]] if kind == "Polygon" else geom["arcs"]
    coordinates = [p for rings in parts for p in polygons(rings, arcs)]
    for r in (r for p in coordinates for r in p):
        assert all(abs(a[0] - b[0]) <= 180 or a[1] == b[1] == -90 for a, b in zip(r, r[1:])), "a ring jumps across the map"
    return {"type": "MultiPolygon", "coordinates": coordinates}


def convert(topology, object_name="land"):
    arcs = decode_arcs(topology)
    obj = topology["objects"][object_name]
    geometries = obj["geometries"] if obj["type"] == "GeometryCollection" else [obj]
    features = [
        {"type": "Feature", "properties": {}, "geometry": geometry(g, arcs)}
        for g in geometries
    ]
    return {"type": "FeatureCollection", "features": features}


def main(argv):
    source = argv[1] if len(argv) > 1 else DEFAULT_INPUT
    target = argv[2] if len(argv) > 2 else DEFAULT_OUTPUT
    with open(source, encoding="utf-8") as f:
        topology = json.load(f)
    collection = convert(topology)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "w", encoding="utf-8") as f:
        json.dump(collection, f, separators=(",", ":"))
        f.write("\n")
    count = sum(
        len(feat["geometry"]["coordinates"]) if feat["geometry"]["type"] == "MultiPolygon" else 1
        for feat in collection["features"]
    )
    print(f"wrote {target}: {len(collection['features'])} feature(s), {count} polygon(s), {os.path.getsize(target)} bytes")


if __name__ == "__main__":
    main(sys.argv)
