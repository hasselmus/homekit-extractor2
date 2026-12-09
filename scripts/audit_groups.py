#!/usr/bin/env python3
"""Read-only HomeKit service-group audit; Python 3 standard library only.

Usage: python3 scripts/audit_groups.py ~/Documents/homekit_export.json
Findings are review candidates, not proof of unintended behaviour.
"""
import argparse
import json
from collections import defaultdict
from pathlib import Path

POWER = "00000025-0000-1000-8000-0026BB765291"


def uid(value):
    return str(value or "").upper()


def power_writes(actions):
    result = defaultdict(set)
    for action in actions:
        if action.get("characteristicType", "").upper() != POWER:
            continue
        key = uid(action.get("characteristicUniqueIdentifier"))
        value = action.get("targetValue")
        if key and type(value) in (bool, int, float) and value in (0, 1):
            result[key].add("ON" if value else "OFF")
        elif key:
            result[key].add("UNKNOWN (" + repr(value) + ")")
    return result


def member_label(service):
    return service.get("accessoryName") or service.get("serviceName") or uid(service.get("serviceUniqueIdentifier"))


def audit(data):
    if "_merge" in data or "serviceGroups" not in data:
        raise ValueError("Use the raw app export with serviceGroups, not a merged or older export.")
    groups = data["serviceGroups"]
    scenes = data["scenes"]
    automations = data["automations"]
    by_id = {uid(s["uniqueIdentifier"]): s for s in scenes if s.get("uniqueIdentifier")}
    references = defaultdict(list)
    effective = []
    unresolved = []
    for automation in automations:
        name = automation["name"] + (" [disabled]" if automation.get("enabled") is False else "")
        actions = []
        sources = []
        for action_set in automation.get("actionSets", []):
            if action_set.get("isSceneReference"):
                key = uid(action_set.get("uniqueIdentifier"))
                scene = by_id.get(key)
                if scene is None:
                    unresolved.append(name + ": " + action_set.get("name", "unnamed scene"))
                    scene = action_set.get("resolvedScene") or action_set
                references[key].append(name)
                sources.append((scene.get("name", "unnamed scene"), power_writes(scene.get("actions", []))))
                actions.extend(scene.get("actions", []))
            else:
                actions.extend(action_set.get("actions", []))
        effective.append((name, power_writes(actions), sources))

    scene_writes = [(s, power_writes(s.get("actions", []))) for s in scenes]
    findings = 0
    affected_groups = 0
    print("Home:", data.get("homeName", "unknown"))
    print(f"{len(groups)} groups; {len(scenes)} scenes; {len(automations)} automations")
    print("Power-state writes only. Partial/mixed targets may be intentional.")
    print("\nGROUP INVENTORY AND FINDINGS")
    for group in sorted(groups, key=lambda g: g["name"].casefold()):
        services = group.get("services", [])
        print(f"\n{group['name']} ({len(services)} services)")
        if not services:
            print("  EMPTY GROUP")
            continue
        rooms = defaultdict(list)
        members = {}
        for service in services:
            label = member_label(service)
            rooms[service.get("roomName") or "unassigned"].append(label)
            for char in service.get("characteristics", []):
                if char.get("characteristicType", "").upper() == POWER and char.get("uniqueIdentifier"):
                    members[uid(char["uniqueIdentifier"])] = label
        if len(rooms) > 1:
            print("  ROOM REVIEW: " + "; ".join(f"{r}: {', '.join(sorted(names))}" for r, names in sorted(rooms.items())))
        if len(members) < 2:
            print("  Fewer than two power-state characteristics; no group comparison.")
            continue
        if len(members) != len(services):
            print("  NOTE: power-state characteristic count differs from service count.")

        def report(label, writes, suffix=""):
            hit = members.keys() & writes.keys()
            if not hit:
                return 0
            missing = members.keys() - hit
            values = set().union(*(writes[k] for k in hit))
            issues = []
            if missing:
                issues.append("PARTIAL: missing " + ", ".join(sorted(members[k] for k in missing)))
            if {"ON", "OFF"} <= values:
                issues.append("MIXED ON/OFF")
            if any(v.startswith("UNKNOWN") for v in values):
                issues.append("UNKNOWN TARGET")
            if not issues:
                return 0
            written = ", ".join(sorted(f"{members[k]}={'/'.join(sorted(writes[k]))}" for k in hit))
            print(f"  {label}: {'; '.join(issues)}")
            print(f"    Writes: {written}{suffix}")
            return 1

        group_findings = 0
        for scene, writes in scene_writes:
            used_by = references[uid(scene.get("uniqueIdentifier"))]
            suffix = "; used by: " + ", ".join(sorted(set(used_by))) if used_by else ""
            group_findings += report("Scene " + scene["name"], writes, suffix)
        for name, writes, sources in effective:
            relevant = sorted({n for n, w in sources if members.keys() & w.keys()})
            suffix = "; contributing scenes: " + ", ".join(relevant) if relevant else ""
            group_findings += report("Automation " + name, writes, suffix)
        if not group_findings:
            print("  No partial or mixed power writes found.")
        findings += group_findings
        affected_groups += bool(group_findings)
    if unresolved:
        print("\nUNRESOLVED SCENE REFERENCES (inline data used if available)")
        for item in unresolved:
            print("  " + item)
    print(f"\nSummary: {affected_groups} groups with {findings} scene/automation findings; {sum(not g.get('services') for g in groups)} empty groups.")
    print("Scene findings and their automation effects are counted separately.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path, help="Raw homekit_export.json")
    args = parser.parse_args()
    try:
        with args.export.open(encoding="utf-8") as source:
            audit(json.load(source))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(2, f"Audit failed: {exc}\n")


if __name__ == "__main__":
    main()
