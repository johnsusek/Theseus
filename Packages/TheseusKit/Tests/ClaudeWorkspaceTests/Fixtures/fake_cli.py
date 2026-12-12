#!/usr/bin/env -S python3 -I
# Stands in for a one-shot structured Claude query.
import json
import os
import sys

args = sys.argv[1:]
if args[:1] != ["-p"]:
  sys.exit("Expected claude -p")

prompt = sys.stdin.read()
if prompt == "refuse":
  print(json.dumps({"type": "result", "subtype": "error_max_structured_output_retries", "is_error": True}))
else:
  print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "structured_output": {"argv": args, "prompt": prompt, "cwd": os.getcwd()}}))
