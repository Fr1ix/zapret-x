import sqlite3, re, json

db = r"C:\Users\yqxi\AppData\Local\Happ\subs.db"
con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
cur = con.cursor()
cur.execute("SELECT version, tag, updated_at, length(data), data FROM subscriptions")
row = cur.fetchone()
con.close()

ver, tag, upd, ln, data = row
print("version:", ver, "tag:", tag, "updated_at:", upd, "len:", ln)
if isinstance(data, bytes):
    try:
        data = data.decode("utf-8", "replace")
    except Exception:
        data = str(data)

print("FIRST 400:", data[:400].replace("\n", " ")[:400])
schemes = re.findall(r"(vless|vmess|trojan|ss|hysteria2?|tuic|wireguard|ssr|socks)://", data, re.I)
from collections import Counter
print("SCHEMES:", Counter(s.lower() for s in schemes))
# какие ключи есть, если это JSON
try:
    j = json.loads(data)
    if isinstance(j, dict):
        print("JSON KEYS:", list(j.keys())[:20])
except Exception as e:
    print("not json:", e)
# есть ли готовые конфиги xray
print("has 'outbounds':", '"outbounds"' in data)
print("has 'realitySettings':", "realitySettings" in data or "reality" in data.lower())
print("has 'publicKey':", "publicKey" in data)
