# Shared helpers for the scripts that talk to the Cloudflare R2 bucket. Source it, do not run it:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib_r2.sh"
#
# R2 speaks the S3 API, so the AWS CLI does the work (preinstalled on GitHub Actions runners).
#
# Env (the same names as the GitHub Secrets of the workflows; never stored in the repo):
#   R2_ACCOUNT_ID         Cloudflare account id
#   R2_ACCESS_KEY_ID      Access Key ID of the R2 API token (Object Read & Write, bucket bankorg-prd-raw-landing)
#   R2_SECRET_ACCESS_KEY  Secret Access Key of that token
#   R2_ENDPOINT           optional, default https://<R2_ACCOUNT_ID>.r2.cloudflarestorage.com

R2_BUCKET_NAME_DEFAULT="bankorg-prd-raw-landing"

# r2 <aws args...>   e.g. r2 s3 ls s3://bucket/folder/
r2() {
  aws --endpoint-url "$R2_ENDPOINT" "$@"
}

# r2_names <s3 folder uri>   file names directly inside the folder, one per line (nothing when it is empty)
r2_names() {
  r2 s3 ls "$1" 2>/dev/null | awk '{print $4}' || true
}

# require_r2   stop with a clear message when the tool or a value is missing
require_r2() {
  command -v aws >/dev/null || { echo "ERROR: aws CLI not found (it talks to R2 through the S3 API)" >&2; exit 1; }
  local v missing=""
  for v in R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY; do
    [ -n "${!v:-}" ] || missing="$missing $v"
  done
  [ -n "${R2_ENDPOINT:-}" ] || [ -n "${R2_ACCOUNT_ID:-}" ] || missing="$missing R2_ACCOUNT_ID"
  [ -z "$missing" ] || { echo "ERROR: missing environment value(s):$missing" >&2; exit 1; }
  R2_ENDPOINT="${R2_ENDPOINT:-https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com}"
  export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
  export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
  export AWS_DEFAULT_REGION="auto"
  # newer AWS CLI/SDK versions add checksum headers by default; send them only when the API requires them
  export AWS_REQUEST_CHECKSUM_CALCULATION="when_required"
  export AWS_RESPONSE_CHECKSUM_VALIDATION="when_required"
}
