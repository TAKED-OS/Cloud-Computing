"""Check the deployed coursework over HTTP using only synthetic data."""

import argparse
import json
import re
from datetime import datetime, timedelta, timezone
from pathlib import Path

import requests


MARKER = "IND-KMS-baseline-synthetic-marker"
PLAIN_MARKER = "IND-KMS ordinary capsule stays available"


def create(session, base, title, text, encrypted):
    form = session.get(f"{base}/capsules/new", timeout=12)
    form.raise_for_status()
    token = re.search(r'name="_token" value="([^"]+)"', form.text).group(1)
    future = datetime.now(timezone.utc) + timedelta(minutes=8)
    data = {
        "_token": token,
        "title": title,
        "message": text,
        "open_at_utc": future.strftime("%Y-%m-%dT%H:%M:00Z"),
    }
    if encrypted:
        data["encrypt_message"] = "1"
    return session.post(f"{base}/capsules", data=data, allow_redirects=False, timeout=20)


def capsule_id(response):
    assert response.status_code == 302, (response.status_code, "Capsule creation failed")
    return int(response.headers["Location"].split("/")[-1])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("base")
    parser.add_argument("stage", choices=["seed", "opened", "failure", "restored"])
    parser.add_argument("evidence", type=Path)
    args = parser.parse_args()
    session = requests.Session()
    session.trust_env = False
    base = args.base.rstrip("/")
    result = json.loads(args.evidence.read_text()) if args.stage != "seed" else {}
    result["health"] = session.get(f"{base}/health", timeout=10).status_code
    assert result["health"] == 200

    if args.stage == "seed":
        encrypted = create(session, base, "KMS protected capsule", MARKER, True)
        ordinary = create(session, base, "Ordinary capsule", PLAIN_MARKER, False)
        result["protected_id"] = capsule_id(encrypted)
        result["ordinary_id"] = capsule_id(ordinary)
        result["protected_create_status"] = encrypted.status_code
        result["protected_create_ms"] = round(encrypted.elapsed.total_seconds() * 1000)
        sealed = session.get(f"{base}/capsules/{result['protected_id']}", timeout=12)
        result["sealed_hidden"] = (
            sealed.status_code == 200 and MARKER not in sealed.text and "sealed until" in sealed.text
        )
        assert result["sealed_hidden"]
    else:
        protected = session.get(f"{base}/capsules/{result['protected_id']}", timeout=12)
        ordinary = session.get(f"{base}/capsules/{result['ordinary_id']}", timeout=12)
        assert ordinary.status_code == 200 and PLAIN_MARKER in ordinary.text
        result[f"{args.stage}_protected_status"] = protected.status_code
        result[f"{args.stage}_ordinary_status"] = ordinary.status_code
        if args.stage == "failure":
            assert protected.status_code == 503 and "temporarily unavailable" in protected.text
            assert MARKER not in protected.text
            wall = session.get(f"{base}/wall", timeout=12)
            assert wall.status_code == 200
            write = create(session, base, "Failure must not write plaintext", MARKER, True)
            assert write.status_code == 503 and "The capsule was not saved" in write.text
            result["failure_wall_status"] = wall.status_code
            result["failure_write_status"] = write.status_code
        else:
            assert protected.status_code == 200 and MARKER in protected.text
            result[f"{args.stage}_message_matches"] = True
            result[f"{args.stage}_read_ms"] = round(protected.elapsed.total_seconds() * 1000)
    args.evidence.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
