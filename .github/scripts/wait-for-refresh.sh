#!/usr/bin/env bash
# Poll an ASG instance refresh until it finishes. Exit 0 on success, 1 otherwise.
set -euo pipefail
ASG="$1"; ID="$2"
for _ in $(seq 1 80); do   # up to ~40 minutes
  STATUS=$(aws autoscaling describe-instance-refreshes \
    --auto-scaling-group-name "$ASG" --instance-refresh-ids "$ID" \
    --query 'InstanceRefreshes[0].[Status,PercentageComplete]' --output text)
  echo "$(date +%T) $STATUS"
  case "${STATUS%%[[:space:]]*}" in
    Successful) exit 0 ;;
    Failed|Cancelled|RollbackSuccessful|RollbackFailed) exit 1 ;;
  esac
  sleep 30
done
echo "Timed out waiting for instance refresh"; exit 1
