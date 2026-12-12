#!/usr/bin/env bash
# DESTRUCTIVE. Wipe the R2 side and the local generated data, then rebuild the initial load and upload it.
#
#   1) delete every object under $BUCKET   (the daily feeds)
#   2) delete every object under $STATE_URI (the generator state kept between daily runs)
#   3) delete data/generated and the old data/initial files of customers, accounts, transactions
#   4) generate the initial files again, check them (scripts/check_feed.py) and upload them to R2
#
# It does not touch Snowflake: for that run scripts/snowflake_deploy.py (see "Next" printed at the end).
#
# Usage:
#   scripts/reset_environment.sh --confirm <bucket name> [--date YYYY-MM-DD] [--dry-run]
#
#   --confirm   the name of the bucket, e.g. bankorg-prd-raw-landing. Without the flag the script asks for it
#               once, at the start, when it runs in a terminal; without a terminal it stops (exit 2).
#   --date      snapshot date of the initial load (default 2026-12-01, the date generate_initial_data.py writes)
#   --dry-run   print what would be deleted and done; change nothing, ask nothing
#
# Env: BUCKET (default s3://bankorg-prd-raw-landing/core_banking), STATE_URI (default
#      s3://bankorg-prd-raw-landing/_generator_state), R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY
#      (see scripts/lib_r2.sh). Needs the aws CLI and python3.

set -euo pipefail

BUCKET="${BUCKET:-s3://bankorg-prd-raw-landing/core_banking}"
STATE_URI="${STATE_URI:-s3://bankorg-prd-raw-landing/_generator_state}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib_r2.sh
source "$REPO/scripts/lib_r2.sh"
DATE="2026-12-01"
CONFIRM=""
DRY=0

die() { echo "ERROR: $1" >&2; exit "${2:-1}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --confirm) CONFIRM="${2:?--confirm needs the bucket name}"; shift ;;
    --date)    DATE="${2:?--date needs YYYY-MM-DD}"; shift ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" 2 ;;
  esac
  shift
done
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "--date must look like YYYY-MM-DD" 2

# Both locations must be a folder inside a bucket: never the bucket root
for uri in "$BUCKET" "$STATE_URI"; do
  [[ "$uri" =~ ^s3://[^/]+/.+ ]] || die "$uri is not a folder inside a bucket; refusing to delete" 2
done
BUCKET_NAME="${BUCKET#s3://}"; BUCKET_NAME="${BUCKET_NAME%%/*}"

echo "This will:"
echo "  delete  $BUCKET/**"
echo "  delete  $STATE_URI/**"
echo "  delete  $REPO/data/generated"
echo "  delete  the customers, accounts and transactions files in $REPO/data/initial/core_banking"
echo "  create  the initial files again, check them and upload them as snapshot_date=$DATE"

if [ "$DRY" -eq 1 ]; then echo "Dry run: nothing was changed."; exit 0; fi

require_r2
command -v python3 >/dev/null || die "python3 not found" 2

# The one question of the run, asked before anything is touched
if [ -z "$CONFIRM" ]; then
  [ -t 0 ] || die "no terminal to ask the confirmation: pass --confirm $BUCKET_NAME" 2
  read -r -p "Type the bucket name ($BUCKET_NAME) to confirm: " CONFIRM
fi
[ "$CONFIRM" = "$BUCKET_NAME" ] || die "the confirmation does not match the bucket name; nothing was changed"

# 1-2) R2 (an empty folder is not an error)
for uri in "$BUCKET" "$STATE_URI"; do
  if [ -n "$(r2 s3 ls "$uri/" 2>/dev/null | head -1)" ]; then
    r2 s3 rm --recursive "$uri/"
  else
    echo "nothing under $uri/"
  fi
done

# 3) local
rm -rf "$REPO/data/generated"
for ds in customers accounts transactions; do
  rm -f "$REPO"/data/initial/core_banking/$ds/${ds}_original_*.csv
done

# 4) rebuild, check, upload
python3 "$REPO/scripts/generate_initial_data.py"
python3 "$REPO/scripts/check_feed.py" --initial
"$REPO/scripts/upload_to_r2.sh" --date "$DATE" --source initial

cat <<EOF

Done: R2 and local data rebuilt; the initial load is in $BUCKET/*/snapshot_date=$DATE/.
Next:
  python3 scripts/snowflake_deploy.py --reset-data --deploy --load-initial $DATE
  then GitHub Actions: run "Daily dbt" with date = $DATE
EOF
