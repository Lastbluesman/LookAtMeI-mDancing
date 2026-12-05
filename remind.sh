${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК"

    ;;

  afternoon)
    if [ "$IS_WORK_DAY" = "yes" ]; then
      MID="$(pick "${AFTERNOON_WORK[@]}")"
      BEER="$(pick "${BEER_AFTERNOON[@]}")"
    else
      MID="$(pick "${AFTERNOON_OFF[@]}")"
      BEER="$(pick "${BEER_AFTERNOON[@]}")"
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

# Если даже сообщение без шутки длиннее подписи к фото, отправляем фото
# отдельно, а текст — отдельным сообщением (лимит обычного сообщения 4096).
if [ "$(caption_fits "$MSG")" = "yes" ]; then
  send_photo "$CAT_URL" "$MSG"
else
  send_photo "$CAT_URL" ""
  send_message "$MSG"
fi
