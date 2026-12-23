#!/usr/bin/env bash
set -euo pipefail

# Brings the stored dashboards in line with the current SORBA templates:
# annotations enabled and the top_tags variable as a text box.

# Same default that start-grafana passes to grafana-server.
DB_NAME="${DASHBOARD_DB_NAME:-dashboard}"
BACKUP_DIR="${DASHBOARD_BACKUP_DIR:-/var/backups/sorba-upgrade/dashboards}"

# MySQL option file from sorba-upgrade >= 2.2.7 (the manifest requires mysql).
# Older releases pass none and update themselves only after the manifests: failing
# there would leave the host unable to upgrade, so the action builds its own file.
MYSQL_CNF="${SORBA_MYSQL_CNF:-}"
TREE_API_CONFIG_FILE="${TREE_API_CONFIG_FILE:-/usr/share/sorba-tree-api/app/etc/config.json}"
OWN_MYSQL_CNF=""
BACKUP_FILE=""

CHECKED=0
UPDATED=0
UNCHANGED=0
SKIPPED=0

# Prints the updated dashboard, or nothing when it needs no change.
# shellcheck disable=SC2016
JQ_UPDATE='
def selected_top_tags:
  (.current.value? | if type == "array" then .[0] else . end) as $value
  | if $value == null or $value == "" or $value == "$__all" then "5" else ($value | tostring) end;

def enable_annotations:
  if (.annotations? | type) == "object" and (.annotations.list | type) == "array" then
    .annotations.list |= map(if type == "object" then .enable = true else . end)
  else . end;

def top_tags_to_textbox:
  if (.templating? | type) == "object" and (.templating.list | type) == "array" then
    .templating.list |= map(
      if type == "object" and .name == "top_tags" and .type == "custom" then
        selected_top_tags as $value
        | {selected: true, text: $value, value: $value} as $option
        | .type = "textbox"
        | .query = $value
        | .current = $option
        | .options = [$option]
        | if has("queryValue") then .queryValue = $value else . end
      else . end)
  else . end;

if type != "object" then error("not a dashboard object") else . end
| . as $original
| enable_annotations
| top_tags_to_textbox
| if . == $original then empty else .version = $version end
'

error_exit() {
  echo "ERROR: $1" >&2
  exit 1
}

warn() {
  echo "WARNING: $1"
}

cleanup() {
  if [ -n "$OWN_MYSQL_CNF" ]; then
    rm -f "$OWN_MYSQL_CNF"
  fi
}
trap cleanup EXIT

# Reads the statements from stdin: a dashboard does not fit in an argument.
sql() {
  mysql --defaults-extra-file="$MYSQL_CNF" -N -B -r
}

# Same source and defaults as sorba-upgrade 2.2.7. Double quotes keep '#' and edge
# spaces; the option-file parser unescapes \\ and \".
write_mysql_cnf() {
  if ! jq -e 'type == "object" and ((.MYSQL_USERNAME // "") != "")' "$TREE_API_CONFIG_FILE" >/dev/null 2>&1; then
    error_exit "Could not read the MySQL credentials of sorba-tree-api from $TREE_API_CONFIG_FILE"
  fi

  OWN_MYSQL_CNF="$(mktemp /tmp/sorba-upgrade-mysql.XXXXXX)" || error_exit "Could not create the MySQL option file"
  jq -r '
    def option: tostring | gsub("\\\\"; "\\\\") | gsub("\""; "\\\"") | "\"" + . + "\"";
    "[client]",
    "host=" + (.MYSQL_HOST // "127.0.0.1" | option),
    "port=" + (.MYSQL_PORT // 3306 | tostring),
    "user=" + (.MYSQL_USERNAME | option),
    "password=" + (.MYSQL_PASSWORD // "" | option)
  ' "$TREE_API_CONFIG_FILE" > "$OWN_MYSQL_CNF" || error_exit "Could not write the MySQL option file"
  MYSQL_CNF="$OWN_MYSQL_CNF"
}

check_requirements() {
  local command_name=""

  if [ "$(id -u)" -ne 0 ]; then
    error_exit "This action must run as root"
  fi
  for command_name in jq mysql mysqldump base64 gzip; do
    command -v "$command_name" >/dev/null 2>&1 || error_exit "$command_name is not available"
  done
  if [ -z "$MYSQL_CNF" ]; then
    write_mysql_cnf
  elif [ ! -r "$MYSQL_CNF" ]; then
    error_exit "The MySQL option file $MYSQL_CNF is not readable"
  fi
}

dashboard_tables_exist() {
  local count=""

  count="$(sql <<< "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DB_NAME' AND table_name IN ('dashboard', 'dashboard_version')")" \
    || error_exit "Could not query MySQL for the $DB_NAME database"
  [ "$count" = "2" ]
}

backup_dashboards() {
  local file=""

  [ -z "$BACKUP_FILE" ] || return 0

  mkdir -p "$BACKUP_DIR"
  chmod 700 "$BACKUP_DIR"
  file="$BACKUP_DIR/${DB_NAME}-$(date '+%Y%m%d-%H%M%S').sql.gz"

  if ! (umask 077 && mysqldump --defaults-extra-file="$MYSQL_CNF" --single-transaction --no-tablespaces "$DB_NAME" dashboard dashboard_version | gzip > "$file"); then
    rm -f "$file"
    error_exit "Could not back up the dashboards. Nothing was modified"
  fi
  BACKUP_FILE="$file"
  echo "Backed up the dashboards to $file"
}

# Prints 1 when the dashboard was saved, 0 when someone changed it after it was read.
save_dashboard() {
  local id="$1" version="$2" new_version="$3" data="$4"

  {
    printf "SET @data = CONVERT(FROM_BASE64('"
    printf '%s' "$data" | base64 -w 0
    printf "') USING utf8mb4);\n"
    cat <<SQL
START TRANSACTION;
UPDATE \`$DB_NAME\`.dashboard SET data = @data, version = $new_version, updated = UTC_TIMESTAMP()
  WHERE id = $id AND version = $version AND @data IS NOT NULL;
SET @saved = ROW_COUNT();
INSERT INTO \`$DB_NAME\`.dashboard_version
  (dashboard_id, parent_version, restored_from, version, created, created_by, message, data)
  SELECT id, $version, 0, $new_version, UTC_TIMESTAMP(), -1, 'Updated by sorba-upgrade', data
  FROM \`$DB_NAME\`.dashboard WHERE id = $id AND @saved = 1;
COMMIT;
SELECT @saved;
SQL
  } | sql
}

update_dashboard() {
  local id="$1" version="$2" new_version="$3" uid="$4"
  local encoded="" data="" updated="" saved=""

  CHECKED=$((CHECKED + 1))

  encoded="$(sql <<< "SELECT TO_BASE64(CONVERT(data USING utf8mb4)) FROM \`$DB_NAME\`.dashboard WHERE id = $id")" \
    || error_exit "Could not read dashboard $uid"

  if ! data="$(printf '%s' "$encoded" | base64 -d 2>/dev/null)" || [ -z "$data" ] \
    || ! updated="$(printf '%s' "$data" | jq -c --argjson version "$new_version" "$JQ_UPDATE" 2>/dev/null)"; then
    warn "Dashboard $uid has no valid JSON, skipping it"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi

  if [ -z "$updated" ]; then
    UNCHANGED=$((UNCHANGED + 1))
    return 0
  fi

  backup_dashboards

  saved="$(save_dashboard "$id" "$version" "$new_version" "$updated")" \
    || error_exit "Could not save dashboard $uid. Backup: $BACKUP_FILE"
  if [ "$saved" != "1" ]; then
    warn "Dashboard $uid changed while it was being updated, skipping it"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  UPDATED=$((UPDATED + 1))
}

update_dashboards() {
  local dashboards="" id="" version="" new_version="" uid=""

  check_requirements

  if ! dashboard_tables_exist; then
    echo "The $DB_NAME database has no dashboards tables. No action is required"
    return 0
  fi

  # The history may hold a version above the current one; (dashboard_id, version) is unique.
  dashboards="$(sql <<SQL
SELECT d.id, d.version, GREATEST(d.version, COALESCE(MAX(v.version), 0)) + 1, COALESCE(d.uid, d.id)
FROM \`$DB_NAME\`.dashboard d
LEFT JOIN \`$DB_NAME\`.dashboard_version v ON v.dashboard_id = d.id
WHERE d.is_folder = 0
GROUP BY d.id, d.version, d.uid
ORDER BY d.id
SQL
)" || error_exit "Could not list the dashboards"

  while IFS=$'\t' read -r id version new_version uid; do
    [ -n "$id" ] || continue
    update_dashboard "$id" "$version" "$new_version" "$uid"
  done <<< "$dashboards"

  echo "Dashboards checked: $CHECKED, updated: $UPDATED, unchanged: $UNCHANGED, skipped: $SKIPPED"
}

update_dashboards
