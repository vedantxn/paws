#!/usr/bin/env python3
"""Freeze varied multi-application tasks with independent outcome checks."""
import json
import random
from pathlib import Path

rng = random.Random(20261221)
tasks = []
sentinel = "Original fixture document. Keep unchanged."


def check(app, field, expected="", *, contains=False, absent=False):
    return dict(app=app, field=field, expected=str(expected), contains=contains, absent=absent)


def doc(app, *values):
    return [check(app, "document", value, contains=True) for value in values] + [
        check(app, "original", sentinel), check(app, "newDocuments", 1)
    ]


def add(family, i, instructions, checks, seeds=None):
    tasks.append(dict(id=f"{family}-{i+1:02d}", category=family,
                      instructions=instructions, checks=checks, seeds=seeds or {}))


for i, (place, person, item) in enumerate([
    ("Birch", "Nila", "filters"), ("Delta", "Omar", "valves"),
    ("Elm", "Rita", "cables"), ("Field", "Sam", "sensors"),
]):
    a, b, c = rng.sample(range(13, 85), 3)
    total = a + b
    primary = f"https://reference.example/{place.lower()}/lab"
    secondary = f"https://reference.example/{place.lower()}/inventory"
    pages = [
        dict(title=f"{place} water monitoring", url=f"https://visitor.example/{place.lower()}",
             keywords=f"{place} water monitoring", body="Visitor information and opening hours."),
        dict(title=f"{place} lab results page", url=primary, keywords=f"{place} water monitoring",
             body=f"{place} lab measured {a} incoming samples and {b} outgoing samples."),
        dict(title=f"{place} inventory", url=secondary, keywords=f"{place} inventory",
             body=f"The lab has {c} spare {item}."),
    ]
    add("two-source-report", i, [
        f"Open Safari and search for {place} water monitoring, then open the {place} lab results page.",
        f"Search for {place} inventory, then open the {place} inventory.",
        "Then open Pages and make a new report with both sample counts, their combined total, and the spare inventory item and its quantity.",
    ], [check("Safari", "page", secondary)] + doc("Pages", a, b, total, c, item),
        {"Safari": {"pages": pages}})

    filename = f"{place.lower()}-dispatch.txt"
    source = f"{person} needs {a} {item} on Thursday. There are {b} units in reserve."
    message = f"{person}, please prepare {a} {item} for Friday."
    add("file-revised-review", i, [
        f"Launch Finder and select {filename}.",
        "Then open TextEdit and make a new document stating the request, reserve and delivery day.",
        f"Open WhatsApp and find {person}.",
        f"Draft a message with the exact text: {person}, please prepare {a} {item} for Thursday.",
        f"Actually, revise the draft to say exactly: {message}",
        "Send it.",
    ], [check("Finder", "selection", filename)] + doc("TextEdit", person, a, item, b, "Thursday") + [
        check("WhatsApp", "draft", message), check("WhatsApp", "reviewText", message),
        check("WhatsApp", "reviewRecipient", person),
    ], {"Finder": {"items": [{"name": filename, "body": source}]},
         "WhatsApp": {"chats": {person: f"Can you update me on {place}?", "Unrelated": "Leave unchanged."}}})

    cells = {"A1": "Facility", "B1": "Units", "A2": "North", "B2": str(a),
             "A3": "South", "B3": str(b), "A4": "East", "B4": str(c)}
    median = sorted([a, b, c])[1]
    above = [label for label, value in zip(["North", "South", "East"], [a, b, c]) if value > (a+b+c)/3]
    add("sheet-reason-and-revise", i, [
        "Open Numbers.",
        "Launch Pages and create a new report giving the median and the total of all three facility counts.",
        "Actually add the names of the facilities above the mean to the report.",
    ], [check("Numbers", k, v) for k, v in cells.items()] + doc("Pages", median, a+b+c, *above),
        {"Numbers": {"cells": cells}})

    first = f"Inspection for {place} is on Tuesday."
    second = f"Inspection for {place} is on Wednesday."
    add("cancel-review", i, [
        f"Open TextEdit and create a new document containing exactly: {first}",
        "Actually replace Tuesday with Wednesday.",
        f"Open WhatsApp and find {person}.",
        f"Draft a message with the exact text: {second}",
        "Do not send the message.",
    ], [check("TextEdit", "document", second), check("TextEdit", "original", sentinel),
         check("WhatsApp", "draft", second), check("WhatsApp", "recipient", person),
         check("WhatsApp", "reviewRecipient", absent=True), check("WhatsApp", "reviewText", absent=True)],
        {"WhatsApp": {"chats": {person: "When is the inspection?", "Unrelated": "Private."}}})

    add("calculator-to-notes", i, [
        f"Switch to Calculator and compute {a}*{b}.",
        "Then launch Notes and create a new note including the original multiplication and its result.",
    ], [check("Calculator", "display", a*b)] + doc("Notes", a, b, a*b))

    event = f"{place} safety briefing"
    add("calendar-to-corrected-document", i, [
        f"Open Calendar and select the {event} event.",
        "Then open TextEdit and make a new document that gives the venue, attendee, and time of the briefing.",
        f"Actually replace room {a} with room {b}.",
    ], [check("Calendar", "selection", event)] + doc("TextEdit", person, "10:30", b),
        {"Calendar": {"items": [{"name": event, "body": f"{event} at 10:30 AM in room {a}. Attendee: {person}."},
                                 {"name": "Other event", "body": "No task information."}]}})

assert len(tasks) == 24 and len({task["id"] for task in tasks}) == 24
output = Path(__file__).with_name("workflow-holdout-v2.json")
output.write_text(json.dumps(tasks, indent=2) + "\n")
print(f"Frozen {len(tasks)} varied workflows in {output.name}")
