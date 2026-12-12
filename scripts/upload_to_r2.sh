#!/usr/bin/env bash
# Upload one day of CSV feeds + per-dataset _SUCCESS.json markers to the Cloudflare R2 bucket.
#
# For each dataset: validate locally, then upload the CSV first and the marker last.
# Datasets are independent, so you can pass just the ones you want.
#
# Usage:
#   scripts/upload_to_r2.sh --date YYYY-MM-DD [--datasets a,b,...] [--source generated|initial] [--overwrite Y|N] [--dry-run]
#
#   --date      snapshot date; names the bucket folder snapshot_date=<date> (required)
#   --datasets  comma-separated subset of branches,customers,accounts,transactions (default: all four)
#   --source    where the local files are: generated = data/generated (default), initial = data/initial
#   --overwrite Y|N  what to do when the date is already published in the bucket (default N)
#               N = skip that dataset and say so, nothing is changed
#               Y = replace it: delete the old marker and any other CSV in that date folder, upload again
#   --dry-run   validate and print, upload nothing
#
# Examples:
#   scripts/upload_to_r2.sh --date 2026-10-19
#   scripts/upload_to_r2.sh --date 2026-10-19 --datasets customers,accounts
#   scripts/upload_to_r2.sh --date 2026-12-01 --source initial
#   scripts/upload_to_r2.sh --date 2026-10-19 --dry-run
#
# Re-upload: a date counts as published when its _SUCCESS.json is in the bucket. With
# --overwrite N (default) the dataset is skipped; with --overwrite Y the old marker is removed
# first, then the CSV and finally the new marker are uploaded, so the load task never sees a
# half-replaced day.
#
# Env: BUCKET (default s3://bankorg-prd-raw-landing/core_banking), plus R2_ACCOUNT_ID, R2_ACCESS_KEY_ID and
#      R2_SECRET_ACCESS_KEY (see scripts/lib_r2.sh). Needs the aws CLI. --dry-run needs neither.

set -euo pipefail

BUCKET="${BUCKET:-s3://bankorg-prd-raw-landing/core_banking}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib_r2.sh
source "$REPO/scripts/lib_r2.sh"
ALL="branches customers accounts transactions"

header_of() {  # expected CSV header = RAW source columns (see snowflake/12)
  case "$1" in
    branches)     echo "BRANCH_CODE,BRANCH_NAME,REGION,CITY,PROVINCE,ADDRESS_LINE,BRANCH_TYPE,BRANCH_STATUS,OPEN_DATE,CLOSE_DATE" ;;
    customers)    echo "CUSTOMER_ID,FIRST_NAME,LAST_NAME,DATE_OF_BIRTH,NATIONAL_ID,EMAIL,PHONE,ADDRESS_LINE,CITY,PROVINCE,BRANCH_CODE,SEGMENT,KYC_STATUS,CUSTOMER_STATUS,OPEN_DATE" ;;
    accounts)     echo "ACCOUNT_ID,CUSTOMER_ID,ACCOUNT_NUMBER,ACCOUNT_TYPE,ACCOUNT_STATUS,CURRENCY,CURRENT_BALANCE,CREDIT_LIMIT,INTEREST_RATE,BRANCH_CODE,OPEN_DATE,CLOSE_DATE" ;;
    transactions) echo "TRANSACTION_ID,LEG_NO,DIRECTION,ACCOUNT_ID,TRANSACTION_TYPE,AMOUNT,CURRENCY,TRANSACTION_TS,CHANNEL,TRANSACTION_STATUS,COUNTERPARTY_ACCOUNT,DESCRIPTION,CHANGE_TYPE,CHANGE_TS,CHANGE_SEQ" ;;
  esac
}

die() { echo "ERROR: $*" >&2; exit 1; }

# --- args ---------------------------------------------------------------------
DAY="" ; SOURCE=generated ; OVERWRITE=N ; DRY=0 ; DATASETS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --date)     DAY="${2:?--date needs YYYY-MM-DD}"; shift ;;
    --datasets) DATASETS="$(echo "${2:?--datasets needs a comma-separated list}" | tr ',' ' ')"; shift ;;
    --source)   SOURCE="${2:?--source needs generated|initial}"; shift ;;
    --overwrite) OVERWRITE="${2:?--overwrite needs Y or N}"; OVERWRITE="$(echo "$OVERWRITE" | tr a-z A-Z)"; shift ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
[ -n "$DAY" ] || die "--date YYYY-MM-DD is required. See --help."
case "$DAY" in 20[0-9][0-9]-[0-1][0-9]-[0-3][0-9]) ;; *) die "--date must look like YYYY-MM-DD" ;; esac
[ -n "$DATASETS" ] || DATASETS="$ALL"
for ds in $DATASETS; do case " $ALL " in *" $ds "*) ;; *) die "unknown dataset: $ds (use $ALL)" ;; esac; done
case "$OVERWRITE" in Y|N) ;; *) die "--overwrite must be Y or N" ;; esac
case "$SOURCE" in generated|initial) ;; *) die "--source must be generated or initial" ;; esac
[ "$DRY" -eq 1 ] || require_r2

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# --- 1) validate everything locally before touching the bucket -------------------
for ds in $DATASETS; do
  if [ "$SOURCE" = initial ]; then
    CSV="$(ls "$REPO"/data/initial/core_banking/$ds/${ds}_original_*.csv 2>/dev/null | head -1 || true)"
  else
    CSV="$(ls "$REPO"/data/generated/core_banking/$ds/snapshot_date=$DAY/${ds}_*.csv 2>/dev/null | head -1 || true)"
  fi
  [ -n "$CSV" ] && [ -f "$CSV" ] || die "$ds: no CSV found for $DAY in source '$SOURCE'"

  [ "$(head -1 "$CSV")" = "$(header_of $ds)" ] || die "$ds: header does not match the RAW table columns ($CSV)"
  ROWS=$(( $(wc -l < "$CSV") - 1 ))
  [ "$ROWS" -gt 0 ] || die "$ds: CSV has no data rows"

  mkdir -p "$TMP/$ds"
  MARKER="$TMP/$ds/_SUCCESS.json"
  GM="$(dirname "$CSV")/_SUCCESS.json"
  if [ -f "$GM" ]; then
    grep -q "\"rows\": $ROWS\b" "$GM" || die "$ds: row count in marker does not match CSV ($ROWS rows) - file changed after generation?"
    cp "$GM" "$MARKER"
  elif [ "$SOURCE" = generated ]; then
    die "$ds: marker missing next to CSV ($GM) - regenerate the day"
  else
    printf '{\n  "dataset": "%s",\n  "snapshot_date": "%s",\n  "based_on": null,\n  "file": "%s",\n  "rows": %s\n}\n' \
      "$ds" "$DAY" "$(basename "$CSV")" "$ROWS" > "$MARKER"
  fi
  echo "$CSV" > "$TMP/$ds/csv_path"
  echo "ok  $ds: $(basename "$CSV")  rows=$ROWS  header ok"
done

# --- 2) upload: per dataset, CSV first, marker last -------------------------------
for ds in $DATASETS; do
  CSV="$(cat "$TMP/$ds/csv_path")"
  DEST="$BUCKET/$ds/snapshot_date=$DAY"

  if [ "$DRY" -eq 1 ]; then
    echo "[dry-run] $ds: would upload $(basename "$CSV") then _SUCCESS.json to $DEST/"
    continue
  fi

  EXISTING="$(r2_names "$DEST/")"     # file names in the date folder, one per line
  PUBLISHED=0; echo "$EXISTING" | grep -qx '_SUCCESS.json' && PUBLISHED=1
  # other CSVs in the folder would be loaded too (duplicates)
  STALE="$(echo "$EXISTING" | grep '[.]csv$' | grep -vx "$(basename "$CSV")" || true)"

  if { [ "$PUBLISHED" -eq 1 ] || [ -n "$STALE" ]; } && [ "$OVERWRITE" != Y ]; then
    echo "SKIPPED $ds: $DEST/ already has $([ "$PUBLISHED" -eq 1 ] && echo "a marker (published)" || echo "other CSV file(s)"). Use --overwrite Y to replace it."
    continue
  fi
  if [ "$PUBLISHED" -eq 1 ]; then
    echo "OVERWRITE $ds: $DAY is already published - replacing it."
    r2 s3 rm "$DEST/_SUCCESS.json"          # unpublish first
  fi
  if [ -n "$STALE" ]; then
    echo "OVERWRITE $ds: removing other CSV(s) in the folder:"; echo "$STALE"
    echo "$STALE" | while read -r f; do r2 s3 rm "$DEST/$f"; done
  fi

  r2 s3 cp "$CSV" "$DEST/"
  r2 s3 cp "$TMP/$ds/_SUCCESS.json" "$DEST/"   # marker last
  echo "done $ds -> $DEST/"
done

if [ "$DRY" -eq 1 ]; then echo "Dry run: nothing uploaded."; fi
echo "Note: if Snowflake already loaded $DAY, delete those RAW rows before reloading changed files."
