import json, hashlib, secrets, sys, http.client, urllib.parse
from bridge import key
url = sys.argv[1] if len(sys.argv)>1 else "http://127.0.0.1:8787"

def send(path, token, data=None):
    dest=urllib.parse.urlsplit(url)
    cls=http.client.HTTPSConnection if dest.scheme=="https" else http.client.HTTPConnection
    c=cls(dest.netloc,timeout=10)
    c.request("POST",path,json.dumps(data or {}).encode(),headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"})
    r=c.getresponse()
    body=r.read()
    assert r.status in [200,204,401],r.status
    return r.status,json.loads(body) if body else {}
def rpc(method, params={}):
    return send("/mcp",key(),{"id":1,"jsonrpc":"2.0","method":method,"params":params})[1]["result"]
assert send("/mcp","invalid")[0]==401
assert rpc("initialize")["serverInfo"]["name"]=="OpenVision"
assert rpc("tools/list")["tools"][0]["name"]=="openvision_reply"
secret=secrets.token_hex(32)
rid=hashlib.sha256(secret.encode()).hexdigest()
call={"name":"openvision_reply","arguments":{"request_id":rid,"answer":"Synthetic test only"}}
assert not rpc("tools/call",call)["isError"]
assert rpc("tools/call",call)["isError"]
assert send("/reply",rid)[0]==204
assert send("/reply",secret)[1]["answer"]=="Synthetic test only"
assert send("/reply",secret)[0]==204
print("8 connector checks passed")
