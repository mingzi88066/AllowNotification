# 横幅风格（临时/持续）改写器：
# 读取 /var/mobile/Library/BulletinBoard/VersionedSectionInfo.plist，
# 把每个 App 的 BBSectionInfoSettings.alertType 从 2（持续）改成 1（临时）。
# 这是 NSKeyedArchiver 归档，逐条解-重编，保持结构不动。
import plistlib, os, sys, shutil

PATH = "/rootfs/var/mobile/Library/BulletinBoard/VersionedSectionInfo.plist"

def rewrite(archive_bytes):
    d = plistlib.loads(archive_bytes)
    o = d["$objects"]
    n = 0
    for x in o:
        if isinstance(x, dict) and "alertType" in x:
            if x["alertType"] != 1:
                x["alertType"] = 1
                n += 1
    if not n:
        return archive_bytes, 0
    return plistlib.dumps(d, fmt=plistlib.FMT_BINARY), n

data = plistlib.load(open(PATH, "rb"))
si = data["sectionInfo"]
total = 0
for bid, raw in list(si.items()):
    if not isinstance(raw, bytes):
        continue
    try:
        new, n = rewrite(raw)
    except Exception as e:
        print(f"skip {bid}: {e}")
        continue
    if n:
        si[bid] = new
        total += n
        print(f"alertType 2->1: {bid}")

if total == 0:
    print("nothing to change")
    sys.exit(0)

shutil.copy2(PATH, PATH + ".bak")
with open(PATH, "wb") as f:
    f.write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
print(f"done, {total} sections changed; backup at {PATH}.bak")
