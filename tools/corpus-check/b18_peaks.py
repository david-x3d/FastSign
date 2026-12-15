"""b18_peaks.py IPA...: storage peak per stage, today and with B20/B21, from the central directory alone.
I = IPA, U = unpacked (sum of uncompressed sizes inside Payload/), Z = STORE zip of the signed folder
(U + local and central headers), M = Mach-O bytes (by magic), L = largest Mach-O (transient copy when zsign
grows a signature: it writes a new file next to the old one). installd's own peak is not knowable here (device).
Prints a TSV in GiB. Run with python3 -I."""
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho  # noqa: E402

G = float(1 << 30)
print("ipa\tI\tU\tU/I\tM/U\tcheck_2I\ttoday_download\ttoday_local\tB20_download\tB20_local\tB21\tworst_today_vs_check")
for p in sys.argv[1:]:
    z = zipfile.ZipFile(p)
    I = os.path.getsize(p)
    U = M = L = hdr = 0
    for i in z.infolist():
        nb = len(i.filename.encode())
        hdr += 30 + 46 + 2 * nb + (40 if i.file_size >= 0xFFFFFFFF else 0)
        if i.is_dir():
            continue
        U += i.file_size
        with z.open(i) as f:
            h = f.read(4)
        if macho.magic_kind(h) or macho.zsign_thinks_macho(h):
            M += i.file_size
            L = max(L, i.file_size)
    Z = U + hdr
    # Today (SignPipeline): unzip needs I+U (IPA deleted only after unzip for downloads); sign adds L; zip needs U+Z
    # (+I for a local import, which is kept); then Z (+I) while serving.
    dl = max(I + U, U + L, U + Z)
    loc = max(I + U, I + U + L, I + U + Z)
    # B20: no zip. Peak I+U at unzip, then U (+I local) while serving.
    b20d = max(I + U, U + L)
    b20l = I + U + L
    # B21: keep the IPA, extract only the predicate set (about M), sign in place, serve from IPA + extracted.
    b21 = I + M + L
    name = os.path.basename(p)[:-4]
    print("%s\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2fx" % (name, I / G, U / G, U / I, M / U, 2 * I / G, dl / G, loc / G, b20d / G, b20l / G, b21 / G, dl / (2 * I)))
