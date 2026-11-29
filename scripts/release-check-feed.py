"""Prevent release retries from changing extension identity or downgrading the update feed."""
import sys
import xml.etree.ElementTree as ET


def read_feed(path):
    app = ET.parse(path).getroot().find("{*}app")
    version = app.find("{*}updatecheck").attrib["version"]
    return app.attrib["appid"], tuple(int(part) for part in version.split("."))


previous_id, previous_version = read_feed(sys.argv[1])
next_id, next_version = read_feed(sys.argv[2])
if previous_id != next_id or previous_version > next_version:
    sys.exit("Feed identity changed or a newer release is already published")
