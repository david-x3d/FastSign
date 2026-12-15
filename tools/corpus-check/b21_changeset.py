"""b21_changeset.py ORIGINAL.ipa SIGNED.ipa: B21 oracle. Which entries does signing actually change, create or
remove, and does B21's extraction predicate (Mach-O by magic, any Info.plist, anything under _CodeSignature/,
embedded.mobileprovision) cover every changed or created entry? An entry B21 would serve verbatim from the
original IPA although signing changed it is a broken install. Also reports what B21 would extract (its peak) and
original-archive features B21 has to handle when serving original local headers verbatim.
Run with python3 -I.
"""
import collections
import json
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402


def predicate(name, head):
    base = name.rsplit("/", 1)[-1]
    return bool(macho.zsign_thinks_macho(head) or macho.magic_kind(head) or base == "Info.plist"
                or "/_CodeSignature/" in name or base == "embedded.mobileprovision")


def main():
    zo, zs = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
    orig = {}
    for i in zo.infolist():
        orig[i.filename] = i  # last wins, like zsign's unzip
    out = {i.filename: i for i in zs.infolist() if not i.is_dir()}
    r = collections.OrderedDict()
    changed, created, removed, uncovered = [], [], [], []
    extract_bytes = extract_n = 0
    for n, i in orig.items():
        if i.is_dir():
            continue
        with zo.open(i) as f:
            head = f.read(4)
        if predicate(n, head):
            extract_n += 1
            extract_bytes += i.file_size
    for n, i in out.items():
        o = orig.get(n)
        if o is None:
            created.append(n)
            with zs.open(i) as f:
                head = f.read(4)
            if not predicate(n, head):
                uncovered.append(("created", n))
        elif o.CRC != i.CRC or o.file_size != i.file_size:
            changed.append(n)
            with zo.open(o) as f:
                head = f.read(4)
            if not predicate(n, head):
                uncovered.append(("changed", n))
    for n, i in orig.items():
        if not i.is_dir() and n not in out:
            removed.append(n)
    total = sum(i.file_size for i in orig.values())
    r["entries"] = len(orig)
    r["changed"] = len(changed)
    r["created"] = len(created)
    r["removed"] = len(removed)
    r["uncovered_by_predicate"] = uncovered[:20]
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
