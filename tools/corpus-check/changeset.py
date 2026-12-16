"""changeset.py ORIGINAL.ipa SIGNED.ipa: which entries signing changes, creates or removes.

Also checks the extraction rule a zip-native signer would use (Mach-O by magic, any Info.plist, anything under
_CodeSignature/, embedded.mobileprovision): such a signer extracts only those entries and serves every other one
verbatim from the original IPA, so a changed or created entry the rule misses would be a broken install. Reports
how much the rule extracts (that signer's disk peak) and original-archive features it would have to serve as they
are (data descriptors, deflate, missing Unix modes or folder entries, duplicates). Run with python3 -I.
"""
import json
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402


def extracted(name, head):
    """The zip-native signer's extraction rule, from the entry name and its first 4 bytes."""
    base = name.rsplit("/", 1)[-1]
    return bool(macho.zsign_thinks_macho(head) or macho.magic_kind(head) or base == "Info.plist"
                or "/_CodeSignature/" in name or base == "embedded.mobileprovision")


def head(z, info):
    with z.open(info) as f:
        return f.read(4)


def main():
    zo, zs = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
    orig = {i.filename: i for i in zo.infolist()}  # last duplicate wins, like zsign's unzip
    out = {i.filename: i for i in zs.infolist() if not i.is_dir()}
    r = {}
    changed, created, removed, missed = [], [], [], []
    extract_bytes = extract_n = 0
    for n, i in orig.items():
        if i.is_dir():
            continue
        if extracted(n, head(zo, i)):
            extract_n += 1
            extract_bytes += i.file_size
    for n, i in out.items():
        o = orig.get(n)
        if o is None:
            created.append(n)
            if not extracted(n, head(zs, i)):
                missed.append(("created", n))
        elif o.CRC != i.CRC or o.file_size != i.file_size:
            changed.append(n)
            if not extracted(n, head(zo, o)):
                missed.append(("changed", n))
    for n, i in orig.items():
        if not i.is_dir() and n not in out:
            removed.append(n)
    total = sum(i.file_size for i in orig.values())
    r["entries"] = len(orig)
    r["changed"] = len(changed)
    r["created"] = len(created)
    r["removed"] = len(removed)
    r["missed_by_rule"] = missed[:20]
    r["extract_entries"] = extract_n
    r["extract_bytes"] = extract_bytes
    r["total_bytes"] = total
    r["extract_fraction"] = round(extract_bytes / total, 3) if total else 0
    r["changed_examples"] = [c for c in changed if "/_CodeSignature/" not in c][:6]
    r["created_examples"] = created[:6]
    r["removed_examples"] = removed[:6]
    infos = zo.infolist()
    r["orig_data_descriptors"] = sum(1 for i in infos if i.flag_bits & 8)
    r["orig_deflated"] = sum(1 for i in infos if i.compress_type == 8)
    r["orig_no_unix_modes"] = sum(1 for i in infos if i.create_system != 3)
    r["orig_missing_dir_entries"] = not any(i.is_dir() for i in infos)
    r["orig_duplicates"] = len(infos) - len({i.filename for i in infos})
    print(json.dumps(r, indent=1))


if __name__ == "__main__":
    main()
