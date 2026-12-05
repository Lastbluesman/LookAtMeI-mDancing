#!/bin/bash
set -e

BASE_DATE="2026-11-16"
FORCE_MODE="${1:-}"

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
  MODE="$FORCE_MODE"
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

# --- Отправка ---

send_message() {
  for cid in "${TELEGRAM_CHAT_ID}" "${TELEGRAM_TESTER_CHAT_ID}"; do
    if [ -n "$cid" ]; then
      curl -s -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${cid}" \
        --data-urlencode "text=$1" \
        --data-urlencode "parse_mode=HTML"
    fi
  done
}

send_photo() {
  local photo_url="$1"
  local caption="$2"
  for cid in "${TELEGRAM_CHAT_ID}" "${TELEGRAM_TESTER_CHAT_ID}"; do
    if [ -n "$cid" ]; then
      local resp
      resp=$(curl -s -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendPhoto" \
        -F "chat_id=${cid}" \
        -F "photo=${photo_url}" \
        -F "caption=${caption}" \
        -F "parse_mode=HTML")
      if ! echo "$resp" | grep -q '"ok":true'; then
        echo "sendPhoto failed for $cid, falling back to text"
        curl -s -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
          --data-urlencode "chat_id=${cid}" \
          --data-urlencode "text=${caption}" \
          --data-urlencode "parse_mode=HTML" >/dev/null
      fi
    fi
  done
}

pick() {
  local arr=("$@")
  echo "${arr[$((RANDOM % ${#arr[@]}))]}"
}

# --- Дата и день недели ---

DOW_NAMES=("Понедельник" "Вторник" "Среда" "Четверг" "Пятница" "Суббота" "Воскресенье")
MONTHS=("января" "февраля" "марта" "апреля" "мая" "июня" "июля" "августа" "сентября" "октября" "ноября" "декабря")
DAY_NAME="${DOW_NAMES[$((DOW-1))]}"
MONTH_NAME="${MONTHS[$((MONTH_NUM-1))]}"
DATE_STR="${DAY_NAME}, ${DAY_NUM} ${MONTH_NAME}"

# --- Пулы фраз ---

GREETINGS=(
  "☀️ Хорошего дня!"
  "🌅 Доброе утро, боец."
  "👋 Новый день — новые возможности."
  "☕ Утро. Кофе. Поехали."
  "🌞 Подъём — день уже начался."
  "🔥 Просыпайся, день ждёт."
  "🌤 С добрым утром. Ты справишься."
