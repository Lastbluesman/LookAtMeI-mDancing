    fi

    MSG="$(pick "${AFTERNOON_OPENER[@]}")

📅 ${DATE_STR} — ${CYCLE_CONTEXT}

${MID}

${FOOTBALL_LINE}

${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК"

    ;;

  evening)
    if [ "$IS_WORK_DAY" = "yes" ]; then BEER="$(pick "${BEER_EVENING_WORK[@]}")"
    else BEER="$(pick "${BEER_EVENING_OFF[@]}")"; fi

    MSG="$(pick "${EVENING_OPENER[@]}")

$(pick "${EVENING_QUESTION[@]}")

📅 ${DATE_STR} — ${CYCLE_CONTEXT}
Завтра — ${TOMORROW}.${TOMORROW_FOOTBALL}

${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК${MONTH_END}"

    ;;
esac

# Подбираем шутку целиком: если подпись с ней превышает лимит Telegram,
# запрашиваем следующую. Ничего не обрезаем. Если подходящей нет — пропускаем шутку.
JOKE_BLOCK=""
for attempt in $(seq 1 12); do
  JOKE_RAW=$(curl -fsS --connect-timeout 4 --max-time 8 \
    "https://rzhunemogu.ru/api/randjson?CType=1" 2>/dev/null \
    | jq -r '.content // empty' 2>/dev/null || true)

  [ -z "$JOKE_RAW" ] && continue
  JOKE_ESCAPED=$(html_escape "$JOKE_RAW")
  CANDIDATE_BLOCK="😄 <b>Шутка дня:</b>
${JOKE_ESCAPED}"
  CANDIDATE_MSG="${MSG/__JOKE_BLOCK__/$CANDIDATE_BLOCK}"

  if [ "$(caption_fits "$CANDIDATE_MSG")" = "yes" ]; then
    JOKE_BLOCK="$CANDIDATE_BLOCK"
    MSG="$CANDIDATE_MSG"
    break
  fi
done

# Если ни одна шутка не поместилась, отправляем сообщение без неё.
if [ -z "$JOKE_BLOCK" ]; then
  MSG="${MSG/__JOKE_BLOCK__/}"
fi

# Проверяем лимит обычного сообщения Telegram (4096 UTF-16 code units).
TEXT_FITS=$(python3 -c 'import sys,re,html; t=html.unescape(re.sub(r"<[^>]*>", "", sys.argv[1])); print("yes" if len(t.encode("utf-16-le")) // 2 <= 4096 else "no")' "$MSG")
if [ "$TEXT_FITS" != "yes" ]; then
  echo "ERROR: generated message exceeds Telegram's 4096-character text limit." >&2
  exit 1
fi

# При длинном тексте отправляем фото отдельно, затем полный текст.
# Если фото не отправилось, обязательно пробуем отправить текст вместо него.
SEND_FAILED=0
for CHAT_ID in "${RECIPIENT_CHAT_IDS[@]}"; do
  if [ "$(caption_fits "$MSG")" = "yes" ]; then
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" "$MSG"; then
      echo "Photo with caption failed; sending the reminder as text to chat ${CHAT_ID}." >&2
      if ! send_message_to_chat "$CHAT_ID" "$MSG"; then
        SEND_FAILED=1
      fi
    fi
  else
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" ""; then
      echo "Photo without caption failed; continuing with text message." >&2
    fi
    if ! send_message_to_chat "$CHAT_ID" "$MSG"; then
      SEND_FAILED=1
    fi
  fi
done

if [ "$SEND_FAILED" -ne 0 ]; then
  echo "ERROR: one or more recipients did not receive the reminder." >&2
  exit 1
fi

echo "Reminder workflow finished for mode: $MODE (test run: $IS_TEST_RUN)"
