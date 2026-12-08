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
    "light": {
        "bg": "#F2F1EC", "residential": "#EEEDE8", "park": "#DCEAD3", "wood": "#E2ECDA",
        "water": "#BCD7E6", "waterway": "#A7C9DD", "building": "#E4E2DC", "building_line": "#D8D5CE",
        "path": "#FFFFFF", "path_opacity": 0.75,
        "minor": "#FFFFFF", "minor_casing": "#E1DED7",
        "major": "#FFFFFF", "major_casing": "#D5D1C8", "major_subtle": "#E0DDD6",
        "motorway": "#FFFFFF", "motorway_casing": "#CEC9BF", "tunnel": "#F4F3EF", "tunnel_casing": "#DAD7D0",
        "rail": "#D5D2CB", "rail_dash": "#F7F6F2",
        "aero_area": "#ECEBE6", "runway": "#FFFFFF", "taxiway": "#E6E4DE",
        "boundary": "#C9C6BF",
        "street_label": "#6B7079", "path_label": "#8E9299", "halo": "#F2F1EC",
        "water_label": "#5A84A6", "place_label": "#3E434A", "city_label": "#23272D",
    },
    "dark": {
        "bg": "#13171C", "residential": "#161A20", "park": "#15241C", "wood": "#162219",
        "water": "#0D2130", "waterway": "#133048", "building": "#1C2128", "building_line": "#232930",
        "path": "#232931", "path_opacity": 0.8,
        "minor": "#242A32", "minor_casing": "#181C22",
        "major": "#2F3741", "major_casing": "#191E24", "major_subtle": "#262C34",
        "motorway": "#3A434E", "motorway_casing": "#191E24", "tunnel": "#262C34", "tunnel_casing": "#191E24",
        "rail": "#2A3039", "rail_dash": "#13171C",
        "aero_area": "#181C22", "runway": "#262C34", "taxiway": "#20252C",
        "boundary": "#3A414A",
        "street_label": "#8A949F", "path_label": "#6E7782", "halo": "#13171C",
        "water_label": "#4F7FA3", "place_label": "#B7BFC9", "city_label": "#D7DCE2",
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
