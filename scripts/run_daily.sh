#!/usr/bin/env bash
# Generate one day of core-banking feeds and upload it to the R2 bucket (run by the GitHub Actions schedule).
#
# Usage:
#   scripts/run_daily.sh [YYYY-MM-DD]
#
#   date  snapshot date; default = yesterday in Vietnam time (what the 05:00 load tasks load)
#
# The generator evolves the state saved for the previous day, and that state is not in git, so it
# is kept in the R2 bucket: pulled before the run and pushed back after the upload.
#
# Env: STATE_URI (default s3://bankorg-prd-raw-landing/_generator_state), outside core_banking/ so
#      the load never sees it. R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY (see scripts/lib_r2.sh).

set -euo pipefail

STATE_URI="${STATE_URI:-s3://bankorg-prd-raw-landing/_generator_state}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib_r2.sh
source "$REPO/scripts/lib_r2.sh"
require_r2
STATE_DIR="$REPO/data/generated/_state"

DATE="${1:-$(python3 -c "from datetime import datetime, timedelta; from zoneinfo import ZoneInfo; print((datetime.now(ZoneInfo('Asia/Ho_Chi_Minh')) - timedelta(days=1)).date())")}"
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "bad date: $DATE" >&2; exit 1; }
echo "run_daily: snapshot date $DATE"

# 1) Pull the generator state (nothing there yet on the first run: the generator then starts from data/initial)
mkdir -p "$STATE_DIR"
if [ -n "$(r2 s3 ls "$STATE_URI/" 2>/dev/null | head -1)" ]; then
  r2 s3 sync "$STATE_URI/" "$STATE_DIR"
else
  echo "run_daily: no saved state at $STATE_URI, starting from data/initial"
fi

# 2) Generate the day
python3 "$REPO/scripts/generate_daily_data.py" --date "$DATE"

# 3) Check the day is correct double-entry (balanced legs, balances = postings, VND only); stop before the upload if not
python3 "$REPO/scripts/check_feed.py" --date "$DATE"

# 4) Upload the CSVs, then the markers (skips a dataset already published)
"$REPO/scripts/upload_to_r2.sh" --date "$DATE"

# 5) Push the state back
r2 s3 sync "$STATE_DIR" "$STATE_URI/"
echo "run_daily: done $DATE"
