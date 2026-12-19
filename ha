#!/usr/bin/env python3
"""Fast CLI wrapper around HomeAssistantClient for Consuela voice agents.

Usage:
  ./ha list [filter]
  ./ha state <entity_id>
  ./ha call <domain> <service> <eid1[,eid2,...]> [json_data]
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ha_client import HomeAssistantClient


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    cmd = sys.argv[1].lower()
    ha = HomeAssistantClient()

    if cmd == "list":
        summary = ha.get_entity_summary()
        flt = sys.argv[2].lower() if len(sys.argv) >= 3 else ""
        if flt:
            lines = [ln for ln in summary.splitlines() if flt in ln.lower() or ln.startswith(("HOUSE QUIRKS", "- CAVE", "- PLURAL", "AVAILABLE"))]
            print("\n".join(lines))
        else:
            print(summary)
        return 0

    if cmd == "state" and len(sys.argv) >= 3:
        print(json.dumps(ha.get_state(sys.argv[2]), indent=2))
        return 0

    if cmd == "call" and len(sys.argv) >= 5:
        domain = sys.argv[2]
        service = sys.argv[3]
        eids = [x.strip() for x in sys.argv[4].split(",") if x.strip()]
        data = json.loads(sys.argv[5]) if len(sys.argv) >= 6 else None
        res = ha.call_service(domain=domain, service=service, entity_ids=eids, data=data)
        print(json.dumps(res, indent=2))
        return 0 if res.get("ok") else 1

    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
