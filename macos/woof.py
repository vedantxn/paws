"""Private stdin/stdout worker. Keep the weights warm and PCM in memory."""
import base64
import json
import sys

from underdog_woof import Woof

voice = Woof()
voice("Ready.", seed=1)
print("ready", flush=True)
for line in sys.stdin:
    request = json.loads(line)
    try:
        pcm = voice(request["text"][:140], seed=1).astype("<f4").tobytes()
        print(request["id"], base64.b64encode(pcm).decode(), flush=True)
    except Exception:
        print(request["id"], "error", flush=True)
