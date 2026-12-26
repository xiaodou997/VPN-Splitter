# SPDX-License-Identifier: MIT
"""ADR-RULE-GEO-01: turns the CSV of DB-IP into the table that the app carries.

    python3 -I tools/external/regions.py dbip-country-lite-2026-12.csv.gz

The app never downloads anything. The same file always gives the same bytes. Layout, little endian:

    magic "VSREGN01", month as a number (202612), then how many codes, IPv4 rows and IPv6 rows
    codes             2 letters each
    IPv6 starts       the first 64 bits of an address
    IPv4 starts       32 bits
    IPv6 codes, IPv4 codes   one byte each, a position in the codes

A row is valid until the next one starts, and the first one starts at 0.
"""
import gzip, hashlib, ipaddress, json, re, struct, sys
from pathlib import Path

MAGIC = b"VSREGN01"
HEADER = struct.Struct("<8s4I")
TABLE, LOCK = "regions.bin", "build-lock.json"
FOLDER = Path(__file__).resolve().parents[2] / "third-party/dbip"


def rows(text: str) -> tuple[list, list]:
    """Both address families as (start, code). Every address has to be there exactly once."""
    families = {4: [], 6: []}
    last = {4: -1, 6: -1}
    for line in text.splitlines():
        first, end, code = line.split(",")
        first, end = ipaddress.ip_address(first), ipaddress.ip_address(end)
        version = first.version
        if end.version != version or not re.fullmatch("[A-Z]{2}", code) or int(first) != last[version] + 1 or end < first:
            raise ValueError("regions-row")
        last[version] = int(end)
        families[version].append((int(first), code))
    if last != {4: 2**32 - 1, 6: 2**128 - 1}: raise ValueError("regions-coverage")
    # A network of IPv6 has 64 bits. The few smaller parts count as what their first address is.
    whole = {}
    for start, code in families[6]: whole[(start + 2**64 - 1) >> 64] = code
    whole.pop(2**64, None)
    def merged(items):
        result = []
        for start, code in items:
            if not result or result[-1][1] != code: result.append((start, code))
        return result
    return merged(families[4]), merged(sorted(whole.items()))


def table(text: str, month: str) -> bytes:
    ipv4, ipv6 = rows(text)
    codes = sorted({code for _, code in ipv4 + ipv6})
    if len(codes) > 256: raise ValueError("regions-codes")
    place = {code: index for index, code in enumerate(codes)}
    return b"".join([
        HEADER.pack(MAGIC, int(month.replace("-", "")), len(codes), len(ipv4), len(ipv6)), "".join(codes).encode(),
        struct.pack(f"<{len(ipv6)}Q", *(start for start, _ in ipv6)), struct.pack(f"<{len(ipv4)}I", *(start for start, _ in ipv4)),
        bytes(place[code] for _, code in ipv6), bytes(place[code] for _, code in ipv4)])


def lock(folder: Path = FOLDER) -> dict:
    return json.loads((folder / LOCK).read_text(encoding="utf-8"))


def checked(folder: Path = FOLDER) -> Path:
    """The table of this repository, exactly as it was registered."""
    path = folder / TABLE
    if path.is_symlink() or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != lock(folder)["table"]["sha256"]:
        raise ValueError("regions-table")
    return path


def check(app: Path) -> None:
    """The one extension of an app carries exactly this table (the app reads the same file)."""
    found = list((app / "Contents/Library/SystemExtensions").glob("*.systemextension"))
    path = found[0] / "Contents/Resources" / TABLE if len(found) == 1 else None
    if path is None or path.is_symlink() or not path.is_file() or path.read_bytes() != checked().read_bytes():
        raise ValueError("regions-missing")


def main(arguments: list[str]) -> int:
    if len(arguments) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    source = Path(arguments[0])
    month = re.fullmatch(r"dbip-country-lite-(\d{4}-\d{2})\.csv\.gz", source.name)
    if not month:
        print("E_REGIONS_NAME: keep the name of the download, it says which month it is", file=sys.stderr)
        return 2
    packed = source.read_bytes()
    raw = gzip.decompress(packed)
    data = table(raw.decode("ascii"), month[1])
    digest = lambda value, kind="sha256": hashlib.new(kind, value).hexdigest()
    registered = {
        "schema": "vpn-splitter-regions-v1", "name": "IP to Country Lite", "owner": "DB-IP", "month": month[1],
        "license": "CC-BY-4.0", "license_url": "https://creativecommons.org/licenses/by/4.0/", "attribution": "IP Geolocation by DB-IP",
        "attribution_url": "https://db-ip.com", "page": "https://db-ip.com/db/download/ip-to-country-lite",
        "url": "https://download.db-ip.com/free/" + source.name,
        "download": {"bytes": len(packed), "sha256": digest(packed)},
        # The page of DB-IP states the SHA-1 of the unpacked file.
        "csv": {"bytes": len(raw), "sha1": digest(raw, "sha1"), "sha256": digest(raw)},
        "table": {"file": TABLE, "bytes": len(data), "sha256": digest(data)},
    }
    FOLDER.mkdir(parents=True, exist_ok=True)
    (FOLDER / TABLE).write_bytes(data)
    (FOLDER / LOCK).write_text(json.dumps(registered, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(registered, ensure_ascii=False, indent=2))
    print("Compare csv.sha1 with the page of DB-IP before this is committed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
