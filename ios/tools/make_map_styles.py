#!/usr/bin/env python3
"""Generează stilurile de hartă Transit TGM (luminos + întunecat) din Positron (OpenFreeMap / OpenMapTiles).

    python3 ios/tools/make_map_styles.py            # scrie ios/TransitTGM/MapStyles/tgm-light.json și tgm-dark.json

Baza: ios/tools/positron-base.json = styles/positron/style.json din github.com/hyperknot/openfreemap-styles
(MIT; designul Positron: CC BY 4.0, © OpenMapTiles). Datele: © OpenStreetMap, servite de OpenFreeMap. Fără Google.

Ce schimbăm față de Positron (principiile Uber/Bolt: harta e fundal liniștit, transportul iese în față):
- culori proprii, calde-neutre, cu apă și parcuri ușor colorate (orientare în oraș);
- străzile mici primesc contur (se citesc mai bine pe fundalul deschis);
- numele în română (name:ro, apoi name), nu în engleză;
- fără sprite (scutimul de drumuri, iconițe) → o cerere de rețea mai puțin; fără relieful raster de la zoom 0–6.
"""
import copy
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent
BASE = ROOT / "positron-base.json"
OUT = ROOT.parent / "TransitTGM" / "MapStyles"
DOMAIN = "tiles.openfreemap.org"

NAME = ["coalesce", ["get", "name:ro"], ["get", "name"]]

PALETTES = {
    # 9 dec: în stilul hărților Uber – gri neutru-rece, apă și parcuri desaturate, etichete discrete,
    # ca transportul (traseele, autobuzele, stațiile) să fie singurul lucru colorat de pe hartă.
    "light": {
        "bg": "#F2F3F5", "residential": "#EEEFF2", "park": "#DCE9DC", "wood": "#E0EADF",
        "water": "#C5D9E8", "waterway": "#B3CCE0", "building": "#E5E6E9", "building_line": "#DADCE0",
        "path": "#FFFFFF", "path_opacity": 0.8,
        "minor": "#FFFFFF", "minor_casing": "#E1E3E7",
        "major": "#FFFFFF", "major_casing": "#D4D7DC", "major_subtle": "#E3E5E9",
        "motorway": "#FFFFFF", "motorway_casing": "#CBCFD5", "tunnel": "#F5F6F8", "tunnel_casing": "#D9DCE1",
        "rail": "#D4D7DC", "rail_dash": "#F7F8FA",
        "aero_area": "#ECEDF0", "runway": "#FFFFFF", "taxiway": "#E5E6E9",
        "boundary": "#C7CAD0",
        "street_label": "#71757D", "path_label": "#999DA4", "halo": "#F2F3F5",
        "water_label": "#6687A4", "place_label": "#42464D", "city_label": "#25282D",
    },
    "dark": {
        "bg": "#151617", "residential": "#191A1C", "park": "#17211A", "wood": "#18231B",
        "water": "#0E1A25", "waterway": "#132538", "building": "#1F2023", "building_line": "#25262A",
        "path": "#25272A", "path_opacity": 0.8,
        "minor": "#26282C", "minor_casing": "#1A1B1E",
        "major": "#32353A", "major_casing": "#1A1B1E", "major_subtle": "#292B2F",
        "motorway": "#3C3F45", "motorway_casing": "#1A1B1E", "tunnel": "#292B2F", "tunnel_casing": "#1A1B1E",
        "rail": "#2B2D32", "rail_dash": "#151617",
        "aero_area": "#1B1C1F", "runway": "#292B2F", "taxiway": "#222427",
        "boundary": "#3A3D43",
        "street_label": "#8E939A", "path_label": "#6E737A", "halo": "#151617",
        "water_label": "#567E9D", "place_label": "#B8BDC4", "city_label": "#D9DCE0",
    },
}


# culoarea principală pe strat (fill-color / line-color / background-color)
COLOR_KEY = {
    "background": "bg", "park": "park", "water": "water", "landuse_residential": "residential",
    "landcover_wood": "wood", "waterway": "waterway", "building": "building",
    "tunnel_motorway_casing": "tunnel_casing", "tunnel_motorway_inner": "tunnel",
    "aeroway-taxiway": "taxiway", "aeroway-runway-casing": "taxiway", "aeroway-area": "aero_area", "aeroway-runway": "runway",
    "road_area_pier": "bg", "road_pier": "bg",
    "highway_path": "path", "highway_minor": "minor",
    "highway_major_casing": "major_casing", "highway_major_inner": "major", "highway_major_subtle": "major_subtle",
    "highway_motorway_casing": "motorway_casing", "highway_motorway_inner": "motorway", "highway_motorway_subtle": "major_subtle",
    "railway_transit": "rail", "railway_transit_dashline": "rail_dash", "railway_service": "rail",
    "railway_service_dashline": "rail_dash", "railway": "rail", "railway_dashline": "rail_dash",
    "highway_motorway_bridge_casing": "motorway_casing", "highway_motorway_bridge_inner": "motorway",
    "boundary_3": "boundary", "boundary_2": "boundary", "boundary_disputed": "boundary",
}
TEXT_KEY = {
    "waterway_line_label": "water_label", "water_name_point_label": "water_label", "water_name_line_label": "water_label",
    "highway-name-path": "path_label", "highway-name-minor": "street_label", "highway-name-major": "street_label",
    "label_other": "place_label", "label_village": "place_label", "label_town": "place_label", "label_state": "place_label",
    "label_city": "city_label", "label_city_capital": "city_label",
    "label_country_3": "place_label", "label_country_2": "place_label", "label_country_1": "place_label",
}
DROP = {"highway-shield-non-us", "highway-shield-us-interstate", "road_shield_us", "airport"}


def build(kind: str) -> dict:
    p = PALETTES[kind]
    base = json.loads(BASE.read_text())
    s = {
        "version": 8,
        "name": f"Transit TGM – {'luminos' if kind == 'light' else 'întunecat'}",
        "metadata": {"transittgm:source": "OpenFreeMap Positron (MIT, design CC BY 4.0 © OpenMapTiles)"},
        "sources": {"openmaptiles": {"type": "vector", "url": f"https://{DOMAIN}/planet"}},
        "glyphs": f"https://{DOMAIN}/fonts/{{fontstack}}/{{range}}.pbf",
        "layers": [],
    }
    for layer in base["layers"]:
        lid = layer["id"]
        if lid in DROP or layer.get("source") == "ne2_shaded":
            continue
        L = copy.deepcopy(layer)
        paint, layout = L.setdefault("paint", {}), L.setdefault("layout", {})
        layout.pop("icon-image", None)
        for k in [k for k in layout if k.startswith("icon-")]:
            layout.pop(k)
        if not layout:
            L.pop("layout")
        if lid in COLOR_KEY:
            col = p[COLOR_KEY[lid]]
            key = {"background": "background-color", "fill": "fill-color", "line": "line-color"}[L["type"]]
            paint[key] = col
        if lid == "building":
            paint["fill-outline-color"] = p["building_line"]
        if lid == "highway_path":
            paint["line-opacity"] = p["path_opacity"]
        if lid in TEXT_KEY:
            paint["text-color"] = p[TEXT_KEY[lid]]
            paint["text-halo-color"] = p["halo"]
            paint["text-halo-width"] = 1.2
            paint["text-halo-blur"] = 0.5
            if "text-field" in L.get("layout", {}):
                L["layout"]["text-field"] = NAME
        if lid.startswith("landcover_") and lid != "landcover_wood" and kind == "dark":
            paint["fill-color"] = p["residential"]
        s["layers"].append(L)
        # străzile mici: contur sub ele (Positron nu are), ca să se citească pe fundalul deschis
        if lid == "highway_path":
            minor = next(x for x in base["layers"] if x["id"] == "highway_minor")
            c = copy.deepcopy(minor)
            c["id"] = "highway_minor_casing"
            c["paint"] = {"line-color": p["minor_casing"],
                          "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 13, 2.8, 20, 23]}
            c.setdefault("layout", {})
            s["layers"].append(c)
    return s


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for kind in PALETTES:
        out = OUT / f"tgm-{kind}.json"
        out.write_text(json.dumps(build(kind), ensure_ascii=False, separators=(",", ":")))
        print(out, out.stat().st_size, "B")


if __name__ == "__main__":
    main()
