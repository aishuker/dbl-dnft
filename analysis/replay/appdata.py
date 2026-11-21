"""Builds the static data the web prototype reads next to the chain (app/public/neighbourhood):

  buildings.geojson   footprint, ground level and roof height per building, from 3DBAG (CC BY 4.0)
  index.json          per building: token ids, metadata CIDs of passports v1 and v2, units
  passports_v1.json, passports_v2.json   the documents the on-chain CIDs point to (nothing is pinned on IPFS)

    python -m replay.appdata [--no-fetch]      --no-fetch: reuse the 3DBAG answers cached in analysis/data/3dbag
"""
import json, sys, time
from concurrent.futures import ThreadPoolExecutor

import requests

from .chain import ROOT, V1_FILE, V2_FILE, building_id, cid_of, load_passports, unit_doc, unit_id

OUT   = ROOT / "app" / "public" / "neighbourhood"
CACHE = ROOT / "analysis" / "data" / "3dbag"
API   = "https://api.3dbag.nl/collections/pand/items/NL.IMBAG.Pand.{}"

# RD New (EPSG:28992) to WGS84, series approximation of Schreutelkamp and Strang van Hees (error below 1 m)
K = {(0, 1): 3235.65389, (2, 0): -32.58297, (0, 2): -0.24750, (2, 1): -0.84978, (0, 3): -0.06550,
     (2, 2): -0.01709, (1, 0): -0.00738, (4, 0): 0.00530, (2, 3): -0.00039, (4, 1): 0.00033, (1, 1): -0.00012}
L = {(1, 0): 5260.52916, (1, 1): 105.94684, (1, 2): 2.45656, (3, 0): -0.81885, (1, 3): 0.05594,
     (3, 1): -0.05607, (0, 1): 0.01199, (3, 2): -0.00256, (1, 4): 0.00128, (0, 2): 0.00022,
     (2, 0): -0.00022, (5, 0): 0.00026}


def rd_to_wgs84(x: float, y: float) -> list[float]:
    dx, dy = (x - 155000.0) * 1e-5, (y - 463000.0) * 1e-5
    lat = 52.15517440 + sum(k * dx ** p * dy ** q for (p, q), k in K.items()) / 3600
    lon = 5.38720621 + sum(k * dx ** p * dy ** q for (p, q), k in L.items()) / 3600
    return [round(lon, 7), round(lat, 7)]


def fetch(pand_id: str, use_cache_only: bool) -> dict | None:
    path = CACHE / f"{pand_id}.json"
    if path.exists():
        return json.loads(path.read_text())
    if use_cache_only:
        return None
    for attempt in range(4):
        r = requests.get(API.format(pand_id), timeout=30, headers={"User-Agent": "research-client"})
        if r.status_code == 200:
            path.write_text(r.text)
            return r.json()
        if r.status_code == 404:
            return None
        time.sleep(1 + attempt)
    return None


def feature_of(pand_id: str, doc: dict) -> dict | None:
    """Footprint (LoD 0) as a GeoJSON polygon, with heights for extrusion."""
    feat, tr = doc["feature"], doc["metadata"]["transform"]
    obj = feat["CityObjects"].get(f"NL.IMBAG.Pand.{pand_id}")
    if obj is None:
        return None
    lod0 = next((g for g in obj["geometry"] if g["lod"] == "0"), None)
    if lod0 is None:
        return None

    def point(i):
        v = feat["vertices"][i]
        return rd_to_wgs84(v[0] * tr["scale"][0] + tr["translate"][0], v[1] * tr["scale"][1] + tr["translate"][1])

    polygons = []
    for surface in lod0["boundaries"]:
        rings = [[point(i) for i in ring] for ring in surface]
        for ring in rings:
            ring.append(ring[0])
        polygons.append(rings)
    a = obj["attributes"]
    ground, roof = a.get("b3_h_maaiveld"), a.get("b3_h_dak_70p") or a.get("b3_h_dak_max")
    height = round(roof - ground, 1) if ground is not None and roof is not None else None
    geometry = ({"type": "Polygon", "coordinates": polygons[0]} if len(polygons) == 1
                else {"type": "MultiPolygon", "coordinates": polygons})
    return {"type": "Feature", "id": pand_id, "geometry": geometry,
            "properties": {"pand_id": pand_id, "height": height, "floors": a.get("b3_bouwlagen"),
                           "roof_type": a.get("b3_dak_type")}}


def main():
    cache_only = "--no-fetch" in sys.argv
    OUT.mkdir(parents=True, exist_ok=True)
    CACHE.mkdir(parents=True, exist_ok=True)
    v1, v2 = load_passports()

    with ThreadPoolExecutor(6) as pool:
        docs = list(pool.map(lambda p: fetch(p["pand_id"], cache_only), v1))
    features, missing = [], []
    for p, doc in zip(v1, docs):
        f = feature_of(p["pand_id"], doc) if doc else None
        (features.append(f) if f else missing.append(p["pand_id"]))
    (OUT / "buildings.geojson").write_text(json.dumps({"type": "FeatureCollection", "features": features}))

    index = []
    for p1, p2 in zip(v1, v2):
        pand = p1["pand_id"]
        c1, c2 = cid_of(p1), cid_of(p2)
        index.append({
            "pand_id": pand, "token_id": str(building_id(pand)), "year": p1["bouwjaar"],
            "cid_v1": c1, "cid_v2": c2 if p2.get("version", 1) > 1 else None,
            "units": [{"vbo_id": u["vbo_id"], "token_id": str(unit_id(u["vbo_id"])), "use": u["gebruiksdoel"],
                       "area": u["oppervlakte"], "cid": cid_of(unit_doc(pand, u))} for u in p1["verblijfsobjecten"]],
        })
    (OUT / "index.json").write_text(json.dumps(index, separators=(",", ":")))
    (OUT / "passports_v1.json").write_text(V1_FILE.read_text(encoding="utf-8"), encoding="utf-8")
    (OUT / "passports_v2.json").write_text(V2_FILE.read_text(encoding="utf-8"), encoding="utf-8")
    print(f"{len(features)} footprints, {len(missing)} missing {missing[:5]}; "
          f"{sum(1 for b in index if b['cid_v2'])} buildings with a second passport version")


if __name__ == "__main__":
    main()
