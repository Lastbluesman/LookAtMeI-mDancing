#!/bin/bash
set -e

BASE_DATE="2026-11-16"
FORCE_MODE="${1:-}"
# Удаляем пробелы/переводы строк, чтобы случайный whitespace не ломал режим.
FORCE_MODE="$(printf '%s' "$FORCE_MODE" | tr -d '[:space:]')"
IS_TEST_RUN="no"

# Проверяем обязательные секреты до любых внешних запросов.
if [ -z "${TELEGRAM_BOT_TOKEN:-}" ]; then
  echo "ERROR: TELEGRAM_BOT_TOKEN is empty or not configured in GitHub Secrets." >&2
  exit 1
fi
if [ -z "${TELEGRAM_CHAT_ID:-}" ] && [ -z "${TELEGRAM_TESTER_CHAT_ID:-}" ]; then
  echo "ERROR: set TELEGRAM_CHAT_ID or TELEGRAM_TESTER_CHAT_ID in GitHub Secrets." >&2
  exit 1
fi

for cmd in curl jq python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' is not installed." >&2
    exit 1
  fi
done

TODAY=$(TZ=Europe/Moscow date +%Y-%m-%d)
NOW_HHMMSS=$(TZ=Europe/Moscow date +%H:%M:%S)
DOW=$(TZ=Europe/Moscow date +%u)
HOUR=$(TZ=Europe/Moscow date +%-H)
SEED=$(TZ=Europe/Moscow date +%Y%m%d)
DAY_NUM=$(TZ=Europe/Moscow date +%-d)
MONTH_NUM=$(TZ=Europe/Moscow date +%-m)

DAYS_SINCE=$(( ( $(date -d "$TODAY" +%s) - $(date -d "$BASE_DATE" +%s) ) / 86400 ))
CYCLE_POS=$(( (DAYS_SINCE % 6 + 6) % 6 ))
if [ $CYCLE_POS -lt 3 ]; then IS_WORK_DAY="yes"; else IS_WORK_DAY="no"; fi

MORNING_H=$(echo "$SEED 1"   | awk '{srand($1+$2); print 8+int(rand()*3)}')
AFTERNOON_H=$(echo "$SEED 2" | awk '{srand($1+$2); print 13+int(rand()*3)}')
EVENING_H=$(echo "$SEED 3"   | awk '{srand($1+$2); print 20+int(rand()*2)}')

echo "Today: $TODAY | MSK hour: $HOUR | dow: $DOW | cycle_pos: $CYCLE_POS | work: $IS_WORK_DAY"
echo "Slots (MSK): morning=$MORNING_H afternoon=$AFTERNOON_H evening=$EVENING_H"

if [ -n "$FORCE_MODE" ]; then
  # test отправляет утреннее тестовое сообщение только на TELEGRAM_TESTER_CHAT_ID.
  if [ "$FORCE_MODE" = "test" ]; then
    MODE="morning"
    IS_TEST_RUN="yes"
  else
    MODE="$FORCE_MODE"
  fi
elif [ "$HOUR" -eq "$MORNING_H" ]; then
  MODE="morning"
elif [ "$HOUR" -eq "$AFTERNOON_H" ]; then
  MODE="afternoon"
elif [ "$HOUR" -eq "$EVENING_H" ]; then
  MODE="evening"
else
  echo "Not a reminder hour. Skipping."
  exit 0
fi

case "$MODE" in
  morning|afternoon|evening) ;;
  *)
    echo "ERROR: unknown mode '$MODE'. Use an empty value, morning, afternoon, evening or test." >&2
    exit 2
    ;;
esac

# В обычном режиме сохраняем прежнее поведение (основной чат и тестер).
# В test-режиме не трогаем основной чат — только тестовый chat ID.
if [ "$IS_TEST_RUN" = "yes" ]; then
  if [ -z "${TELEGRAM_TESTER_CHAT_ID:-}" ]; then
    echo "ERROR: test mode requires TELEGRAM_TESTER_CHAT_ID in GitHub Secrets." >&2
    exit 1
  fi
  RECIPIENT_CHAT_IDS=("$TELEGRAM_TESTER_CHAT_ID")
else
  RECIPIENT_CHAT_IDS=()
  if [ -n "${TELEGRAM_CHAT_ID:-}" ]; then
    RECIPIENT_CHAT_IDS+=("$TELEGRAM_CHAT_ID")
  fi
  if [ -n "${TELEGRAM_TESTER_CHAT_ID:-}" ]; then
    RECIPIENT_CHAT_IDS+=("$TELEGRAM_TESTER_CHAT_ID")
  fi
fi

echo "Selected mode: ${MODE}; test run: ${IS_TEST_RUN}; recipients: ${#RECIPIENT_CHAT_IDS[@]}"

# --- Отправка ---

send_message() {
  local message="$1"
