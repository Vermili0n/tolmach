#!/usr/bin/env bash
# After a failed build: puts the error lines of the build log into one annotation on the run,
# so they can be read from the run's page without opening the whole log.
log="${1:-build.log}"
if [[ ! -f "$log" ]]; then
  echo "::error title=Build errors::no build log was written"
  exit 0
fi
lines=$(grep -E "error[:\[]|Undefined symbol|ld: |fatal|BUILD FAILED|Spec validation" "$log" | awk '!seen[$0]++' | head -80)
if [[ -z "$lines" ]]; then lines=$(tail -40 "$log"); fi
# A workflow command is one line: escape as GitHub asks.
msg="${lines//'%'/%25}"
msg="${msg//$'\r'/%0D}"
msg="${msg//$'\n'/%0A}"
echo "::error title=Build errors::$msg"
