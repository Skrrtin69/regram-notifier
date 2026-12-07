#!/usr/bin/env python3
"""Check the tap-routing rules without a phone.

    python3 test_routes.py                      built-in rules, samples from routing/samples.tsv
    python3 test_routes.py my_routes.json       a routes.json you want to put on the phone

It takes the rules exactly as they are compiled into the add-on (the JSON literal in
src/RGNRouting.m) or from a routes.json file, and applies the same matching the add-on
does (same order, same two principles) to each sample line:

    expected_rule <TAB> title <TAB> body

Python's regular expressions and the ones iOS uses agree for everything these rules use.
It only checks WHICH rule matches and which route would be attempted; whether Instagram
then opens the right page can only be seen on the phone.
"""
import json
import os
import re
import sys
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
USERNAME = re.compile(r"[A-Za-z0-9._]{1,30}\Z")


def builtin_rules():
    src = open(os.path.join(ROOT, "src", "RGNRouting.m"), encoding="utf-8").read()
    start = src.index("static NSString *RGNDefaultRulesJSON(void)")
    body = src[start:src.index("\n}\n", start)]
    parts = re.findall(r'"((?:[^"\\]|\\.)*)"', body[body.index("return @") :])
    text = "".join(parts)
    # undo C string escapes: \\ -> \, \" -> ", \n -> newline
    text = re.sub(r"\\(.)", lambda m: {"n": "\n", '"': '"', "\\": "\\"}.get(m.group(1), m.group(1)), text)
    return json.loads(text)


def title_shape(title):
    t = title.strip()
    if not t:
        return "empty"
    if t.lower() == "instagram":
        return "appname"
    return "username" if USERNAME.match(t) else "other"


def shape_matches(wanted, shape):
    if not wanted or wanted == "any":
        return True
    if wanted == "nonuser":
        return shape != "username"
    return wanted == shape


def encode(value):
    return urllib.parse.quote(value, safe="._-")


honour_title_regex = True      # set False (--v8) to mimic builds that do not know "titleRegex"


def classify(config, title, body):
    title = re.sub(r"^\[[^\]]{1,40}\]:?\s*", "", title.strip())
    shape = title_shape(title)
    is_dm = shape == "username"
    prefix = config.get("prefix", "^")
    actor = config.get("actor", "([A-Za-z0-9._]{1,30})")
    for rule in config["rules"]:
        if not shape_matches(rule.get("title"), shape):
            continue
        if rule.get("titleRegex") and honour_title_regex and not re.search(rule["titleRegex"], title, re.IGNORECASE):
            continue
        match = None
        pattern = rule.get("body")
        if pattern:
            if is_dm:                      # principle 1: never read the body of a DM
                continue
            pattern = pattern.replace("{prefix}", prefix).replace("{actor}", actor).replace("{more}", config.get("more", ""))
            match = re.search(pattern, body[:400], re.IGNORECASE)
            if not match:
                continue
        route = rule.get("route", "").replace("{title}", encode(title))
        ok = True
        for g in range(1, 10):
            token = "{%d}" % g
            if token in route:
                value = match.group(g) if match and g <= (match.re.groups) and match.group(g) else ""
                if not value:
                    ok = False
                    break
                route = route.replace(token, encode(value))
        if not ok:
            continue
        return rule.get("name", "unnamed"), route
    return "none", ""


def main():
    global honour_title_regex
    if "--v8" in sys.argv:
        sys.argv.remove("--v8")
        honour_title_regex = False
    if len(sys.argv) > 1:
        config = json.load(open(sys.argv[1], encoding="utf-8"))
        source = sys.argv[1]
    else:
        config = builtin_rules()
        source = "built-in rules (src/RGNRouting.m)"
    print(f"rules: {source}, {len(config['rules'])} rules, routing {'on' if config.get('routing', True) else 'OFF'}")
    for rule in config["rules"]:
        if rule.get("body"):
            re.compile(rule["body"].replace("{prefix}", config.get("prefix", "^")).replace("{actor}", config.get("actor", "(.+)")).replace("{more}", config.get("more", "")))
    samples = os.path.join(ROOT, "routing", "samples.tsv")
    bad = 0
    for line in open(samples, encoding="utf-8"):
        line = line.rstrip("\n")
        if not line.strip() or line.startswith("#"):
            continue
        expected, title, body, subtitle = (line.split("\t") + ["", "", ""])[:4]
        rule, route = classify(config, title, body)
        # Mirrors RGNRouteTappedNotification: a username-shaped title WITH a subtitle is a message
        # in a group. Without Instagram's thread id (the relay has none) it opens the inbox,
        # never the sender's 1:1 chat.
        if subtitle.strip() and title_shape(title.strip()) == "username":
            rule, route = "group_inbox", config.get("groupFallbackRoute", "instagram://direct-inbox")
        mark = "ok  " if rule == expected else "FAIL"
        bad += rule != expected
        print(f"{mark} {rule:20s} {route or '(app just opens)':42s} | title={title!r} body={body!r}" + (f" subtitle={subtitle!r}" if subtitle else ""))
    print("all samples match" if not bad else f"{bad} sample(s) did not match the expected rule")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
