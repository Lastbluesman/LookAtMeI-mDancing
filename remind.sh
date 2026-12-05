#!/usr/bin/env bash
# Telegram reminders — rebuilt from the original working script.
# Time zone: Europe/Moscow. Keep BASE_DATE unchanged unless the shift cycle changes.
set -uo pipefail

BASE_DATE="2026-11-16"
REQUESTED_MODE="${1:-${FORCE_MODE:-auto}}"
REQUESTED_MODE="$(printf '%s' "$REQUESTED_MODE" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
[[ -n "$REQUESTED_MODE" ]] || REQUESTED_MODE="auto"

# Required runtime tools. GitHub ubuntu-latest normally provides all of them.
for command_name in curl jq python3 date awk; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'ERROR: required command is missing: %s\n' "$command_name" >&2
    exit 1
  fi
done

# Check the bot token before making any network request.
if [[ -z "${TELEGRAM_BOT_TOKEN:-}" ]]; then
  echo 'ERROR: TELEGRAM_BOT_TOKEN is empty. Check the existing GitHub Secret name.' >&2
  exit 1
fi

# Read Moscow time once so all date/time fields in one message are consistent.
TODAY="$(TZ=Europe/Moscow date +%Y-%m-%d)"
NOW_HHMMSS="$(TZ=Europe/Moscow date +%H:%M:%S)"
DOW="$(TZ=Europe/Moscow date +%u)"
HOUR="$(TZ=Europe/Moscow date +%-H)"
SEED="$(TZ=Europe/Moscow date +%Y%m%d)"
DAY_NUM="$(TZ=Europe/Moscow date +%-d)"
MONTH_NUM="$(TZ=Europe/Moscow date +%-m)"

if ! BASE_EPOCH="$(date -d "$BASE_DATE" +%s 2>/dev/null)"; then
  echo "ERROR: BASE_DATE is invalid: $BASE_DATE" >&2
  exit 1
fi
TODAY_EPOCH="$(date -d "$TODAY" +%s)"
DAYS_SINCE=$(( (TODAY_EPOCH - BASE_EPOCH) / 86400 ))
CYCLE_POS=$(( (DAYS_SINCE % 6 + 6) % 6 ))
if (( CYCLE_POS < 3 )); then IS_WORK_DAY='yes'; else IS_WORK_DAY='no'; fi

# Keep the original deterministic daily random hours: 08–10, 13–15, 20–21 MSK.
MORNING_H="$(printf '%s 1\n' "$SEED" | awk '{ srand($1+$2); print 8+int(rand()*3) }')"
AFTERNOON_H="$(printf '%s 2\n' "$SEED" | awk '{ srand($1+$2); print 13+int(rand()*3) }')"
EVENING_H="$(printf '%s 3\n' "$SEED" | awk '{ srand($1+$2); print 20+int(rand()*2) }')"

printf 'Today: %s | MSK hour: %s | dow: %s | cycle_pos: %s | work: %s\n' "$TODAY" "$HOUR" "$DOW" "$CYCLE_POS" "$IS_WORK_DAY"
printf 'Slots (MSK): morning=%s afternoon=%s evening=%s\n' "$MORNING_H" "$AFTERNOON_H" "$EVENING_H"

IS_TEST_RUN='no'
case "$REQUESTED_MODE" in
  auto)
    if (( HOUR == MORNING_H )); then MODE='morning'
    elif (( HOUR == AFTERNOON_H )); then MODE='afternoon'
    elif (( HOUR == EVENING_H )); then MODE='evening'
    else
      echo 'No reminder scheduled for this Moscow hour. Skipping successfully.'
      exit 0
    fi
    ;;
  morning|afternoon|evening)
    MODE="$REQUESTED_MODE"
    ;;
  test)
    MODE='morning'
    IS_TEST_RUN='yes'
    ;;
  *)
    printf "ERROR: unknown mode '%s'. Allowed: auto, morning, afternoon, evening, test.\n" "$REQUESTED_MODE" >&2
    exit 2
    ;;
esac

# Normal reminders preserve the original behavior: send to both configured chats.
# Test sends only to the tester chat so it cannot spam the main chat.
RECIPIENT_CHAT_IDS=()
if [[ "$IS_TEST_RUN" == 'yes' ]]; then
  if [[ -z "${TELEGRAM_TESTER_CHAT_ID:-}" ]]; then
    echo 'ERROR: test mode requires TELEGRAM_TESTER_CHAT_ID. The secret name is unchanged.' >&2
    exit 1
  fi
  RECIPIENT_CHAT_IDS+=("$TELEGRAM_TESTER_CHAT_ID")
else
  [[ -n "${TELEGRAM_CHAT_ID:-}" ]] && RECIPIENT_CHAT_IDS+=("$TELEGRAM_CHAT_ID")
  [[ -n "${TELEGRAM_TESTER_CHAT_ID:-}" ]] && RECIPIENT_CHAT_IDS+=("$TELEGRAM_TESTER_CHAT_ID")
fi
if (( ${#RECIPIENT_CHAT_IDS[@]} == 0 )); then
  echo 'ERROR: no recipient chat ID is configured. Check TELEGRAM_CHAT_ID / TELEGRAM_TESTER_CHAT_ID.' >&2
  exit 1
fi
printf 'Selected mode: %s | test: %s | recipients: %s\n' "$MODE" "$IS_TEST_RUN" "${#RECIPIENT_CHAT_IDS[@]}"

# Telegram API helpers. API-level errors are checked, not just curl exit status.
send_message_to_chat() {
  local chat_id="$1" message="$2" response
