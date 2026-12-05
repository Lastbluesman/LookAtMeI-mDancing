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
  if ! response="$(curl -sS --connect-timeout 8 --max-time 25 \
      -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
      --data-urlencode "chat_id=${chat_id}" \
      --data-urlencode "text=${message}" \
      --data-urlencode 'parse_mode=HTML' 2>&1)"; then
    printf 'ERROR: sendMessage network error for chat %s: %s\n' "$chat_id" "$response" >&2
    return 1
  fi
  if ! printf '%s' "$response" | jq -e '.ok == true' >/dev/null 2>&1; then
    printf 'ERROR: Telegram sendMessage rejected for chat %s: %s\n' "$chat_id" "$response" >&2
    return 1
  fi
  printf 'Text message sent to chat %s.\n' "$chat_id"
  return 0
}

send_photo_to_chat() {
  local chat_id="$1" photo_url="$2" caption="${3:-}" response
  if ! response="$(curl -sS --connect-timeout 8 --max-time 35 \
      -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendPhoto" \
      -F "chat_id=${chat_id}" \
      -F "photo=${photo_url}" \
      -F "caption=${caption}" \
      -F 'parse_mode=HTML' 2>&1)"; then
    printf 'WARNING: sendPhoto network error for chat %s: %s\n' "$chat_id" "$response" >&2
    return 1
  fi
  if ! printf '%s' "$response" | jq -e '.ok == true' >/dev/null 2>&1; then
    printf 'WARNING: Telegram sendPhoto rejected for chat %s: %s\n' "$chat_id" "$response" >&2
    return 1
  fi
  printf 'Photo message sent to chat %s.\n' "$chat_id"
  return 0
}

pick() {
  local -a values=("$@")
  local count=${#values[@]}
  (( count > 0 )) || return 1
  printf '%s' "${values[RANDOM % count]}"
}

# HTML-escape text received from external services before embedding it in Telegram HTML.
html_escape() {
  python3 -c 'import html,sys; print(html.escape(sys.stdin.read(), quote=False), end="")'
}

# Telegram caption limit is 1024 UTF-16 code units after HTML entities/tags are parsed.
caption_fits() {
  python3 - "$1" <<'PY_CAPTION'
import html, re, sys
value = re.sub(r"</?[A-Za-z][^>]*>", "", sys.argv[1])
value = html.unescape(value)
units = len(value.encode("utf-16-le")) // 2
print("yes" if units <= 1024 else "no")
PY_CAPTION
}

# --- Date labels ---
DOW_NAMES=('Понедельник' 'Вторник' 'Среда' 'Четверг' 'Пятница' 'Суббота' 'Воскресенье')
MONTHS=('января' 'февраля' 'марта' 'апреля' 'мая' 'июня' 'июля' 'августа' 'сентября' 'октября' 'ноября' 'декабря')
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
  "🎯 Утро. Ставим цели, идём вперёд."
  "🍳 Завтрак, кофе, план. Классика."
  "🚀 Поехали. День обещает быть интересным."
)

HYPE_WORK=(
  "Смена не убежит. Ты тоже."
  "Ну что, вперёд. Работа ждёт."
  "Держись, брат. Ты знаешь, что делать."
  "Смена длинная. Ты — сильный. Всё сходится."
  "Соберись. Вечером будет за что себя похвалить."
  "Помни: работу работу, а голову включай."
  "Смена сегодня, пиво вечером. Приоритеты расставлены."
  "Ты уже делал это раньше. Сделаешь и сейчас."
)

HYPE_OFF=(
  "Свобода! Не растранжирь её на диван целиком."
  "Три дня свободы. Начни с чего-то хорошего."
  "Выходной — это святое. Но и полезное никто не отменял."
  "Сделай сегодня хотя бы одно дело из списка. Остальное — потом."
  "Не обязательно быть продуктивным. Достаточно быть в порядке."
  "Выходной, а значит — ты сам решаешь, как его провести."
  "Позволь себе ничего не делать. Это тоже план."
  "Отдых — это не лень. Это инвестиция в следующую смену."
)

BEER_WORK=(
  "Смена 09:00–21:00. Вечером заслужил холодное пиво. 🍺"
  "Работай, а холодное пиво вечером никуда не денется. 🍺"
  "Смена длинная, но пиво уже в холодильнике. 🍺"
  "Главное — дожить до вечера. Холодное пиво ждёт. 🍺"
  "Сегодня смена. А вечером — пиво. Приоритеты ясны. 🍺"
  "Работа — не волк, а пиво — холодное. 🍺"
  "Пиво вечером будет вкуснее, если смена пройдёт нормально. 🍺"
  "Ты на смене. Пиво — дома. Оно ждёт. 🍺"
  "Держись. Награда в холодильнике. 🍺"
  "Одна мысль на весь день: холодное пиво вечером. 🍺"
)

BEER_OFF=(
  "День свободный. Холодное пиво уже ждёт. 🍺"
  "Выходной. Пиво — это план на день. 🍺"
  "Ничего не должен. Пиво открывается само. 🍺"
  "Сегодня можно и с утра, но лучше вечером. Пиво в холодильнике. 🍺"
  "Отдых — это святое. Пиво — его часть. 🍺"
  "День для себя. Начни с кофе, закончи пивом. 🍺"
  "Пиво в выходной — это не привычка, это ритуал. 🍺"
  "Холодное пиво сегодня ощущается особенно правильно. 🍺"
  "Свободный день. Пиво заслужил просто за то, что дожил. 🍺"
  "Выходной без пива — деньги на ветер. 🍺"
)

AFTERNOON_OPENER=(
  "🌤 Дневной чек-ин."
  "🌥 Середина дня. Как ты?"
  "📋 Быстрая сверка на середину дня."
  "⏳ Половина дня позади."
  "🔎 Промежуточная проверка."
  "🎯 Дневной статус."
  "☕ Пауза на 30 секунд. Как дела?"
  "📞 Друг звонит узнать, как ты."
)

AFTERNOON_WORK=(
  "Середина смены. Что осталось до конца?"
  "Смена в разгаре. Как продвигается?"
  "До конца смены ещё есть время. Всё под контролем?"
  "Что-то подотстало? Можно наверстать."
  "Проверь: ничего важного не забыл?"
  "Если устал — это нормально. Дыши."
  "Не забудь поесть по-человечески. Не только кофе."
  "Половина смены. Держи темп."
)

AFTERNOON_OFF=(
  "Середина свободного дня. Что уже сделал?"
  "День идёт. Что осталось из планов?"
  "Успеваешь? Или уже пиво?"
  "Что-то сделал полезное? Хорошо. Что осталось?"
  "Половина выходного позади. Как оно?"
  "Не торопись. У тебя ещё весь день."
  "Если ничего не сделал — тоже вариант. Не кори себя."
  "Свободный полдень. Как хочешь его провести?"
)

BEER_AFTERNOON=(
  "Пиво холодное? 🍺"
  "Пиво ещё в холодильнике? Пусть охлаждается. 🍺"
  "Не забудь: пиво на вечер. 🍺"
  "Холодное пиво — ждёт своего часа. 🍺"
  "Пиво не убежит. 🍺"
  "Проверь, что пиво в холодильнике. Это важно. 🍺"
  "До вечера далеко, но пиво уже ждёт. 🍺"
  "Мысль на вторую половину дня: пиво. 🍺"
)

EVENING_OPENER=(
  "🌙 Итоги дня."
  "🌃 День закрывается."
  "🌌 Вечер. Время подвести черту."
  "📊 Что было — то было. Итоги."
  "🕯 Тихо, спокойно, подводим итоги."
  "🎬 Конец дня. Разбор полётов."
  "🍺 Вечер. Пиво. Разговор."
  "🌆 День закончился. Как он прошёл?"
)

EVENING_QUESTION=(
  "Как прошло?"
  "Что сегодня удалось?"
  "Доволен днём?"
  "Что получилось, что нет?"
  "Какие выводы?"
  "Оцени день по десятибалльной."
  "Что бы сделал иначе?"
  "Что сегодня тебя порадовало?"
)

BEER_EVENING_WORK=(
  "Смена подходит к концу — холодное пиво заслужено. 🍺"
  "Работа сделана, пиво — награда. 🍺"
  "Всё, рабочий день закрыт. Пиво. 🍺"
  "Ты дожил. Пиво ждёт. 🍺"
  "Смена закончилась, начинается пиво. 🍺"
  "Всё, отбой по работе. Открывай. 🍺"
  "Смена позади. Пиво — впереди. 🍺"
  "Ты выжил. Это уже повод. 🍺"
)

BEER_EVENING_OFF=(
  "Пиво холодное? Тогда почему ещё не открыл. 🍺"
  "Выходной день — пиво заслужено. 🍺"
  "Вечер выходного. Пиво. И никаких дел. 🍺"
  "Расслабься, ты в выходном. Пиво уже холодное. 🍺"
  "Пиво? Пиво. 🍺"
  "Идеальный вечер: пиво и ничего не делать. 🍺"
  "Выходной вечер — это святое. Пиво открывай. 🍺"
  "Если не знаешь, что делать — открой пиво. 🍺"
)

TIPS=(
  "💡 Не забивай весь вечер делами. Оставь час на себя."
  "💡 Сон — часть тренировки. Не жертвуй им."
  "💡 Если что-то тянется месяц — либо делай, либо вычеркни."
  "💡 Усталость — это не повод, а сигнал."
  "💡 Одну задачу — сделай сегодня. Одну — перенеси осознанно."
  "💡 20 минут тишины дают больше, чем 2 часа соцсетей."
  "💡 Ты не обязан быть продуктивным 24/7."
  "💡 Завтра новый день, не тяни туда хвосты."
  "💡 Сделал — отметь. Не сделал — забудь. Не тащи."
  "💡 Дыши глубже. Это бесплатно и работает."
  "💡 Вода. Просто выпей стакан воды."
  "💡 10 минут на воздухе полезнее часа в телефоне."
  "💡 Если перегруз — это сигнал, а не повод терпеть."
  "💡 Кофе после 16:00 — плохая идея."
  "💡 Улыбнись. Даже если никто не видит."
)

QUIPS=(
  "Кстати, ты вообще молодец, что до этого дожил."
  "Если что — я в тебя верю. Не подведи."
  "Улыбнись хотя бы раз сегодня. Хотя бы мне."
  "Ты там как, вообще? Работаешь или страдаешь?"
  "Ты заслужил перерыв. Даже если не сделал ничего."
  "Напоминаю: ты не робот. Хотя иногда полезно."
  "Если всё идёт не по плану — это повод его поменять."
  "Не буду грузить. Просто напомнил, что ты красавчик."
  "Холодное пиво не бесконечное. Но пока есть."
  "Держись. Или не держись — главное не сдавайся."
  "Всё получится. Или не всё. Но что-то — точно."
  "Ты справляешься лучше, чем тебе кажется."
)

# --- NEW: пулы цитат для Манчестер Юнайтед ---
WIN_QUOTES=(
  "Вперёд, Красные дьяволы! Великолепная игра!"
  "Что за чувство! Спасибо фанатам за поддержку. Get in, Red Devils!"
  "Сегодня “Олд Траффорд” — настоящий “Театр мечтаний”!"
  "Get innnnn! Красные дьяволы в деле!"
  "Победа есть победа. И эта — особенно сладкая."
  "Дьяволы показали характер. Так держать!"
  "Вот это игра! МЮ в порядке."
  "Три очка в копилку. Красные дьяволы не сдаются."
)

LOSS_QUOTES=(
  "Не стоит расстраиваться, это всего лишь проклятие. Наша удача обязательно изменится!"
  "Мы начинаем думать, что мы прокляты. Но я всё ещё уверен, что всё наладится."
  "Иногда удача просто не на нашей стороне. Но мы продолжаем создавать моменты и верить до конца!"
  "Это всего лишь временные трудности. Красные дьяволы всегда возвращаются сильнее!"
  "Поражение — не конец. Это урок. И мы его усвоим."
  "Сегодня не наш день. Завтра будет наш."
  "Боль проходяща, величие вечно. Вперёд, Юнайтед!"
  "Не сдаваться. Никогда не сдаваться."
)

DRAW_QUOTES=(
  "Ничья — это не поражение. Продолжаем."
  "Одно очко лучше, чем ноль. Двигаемся дальше."
  "Бывает и так. Главное — не останавливаться."
)

# --- NEW: получение футбольных новостей о Манчестер Юнайтед ---
MANUTD_BLOCK=''
FOOTBALL_API_URL="https://raw.githubusercontent.com/openfootball/football.json/master/2026-27/en.1.json"

# Функция для вычисления разницы в днях между двумя датами в формате YYYY-MM-DD.
days_between() {
  local date1="$1" date2="$2"
  local epoch1 epoch2
  epoch1=$(date -d "$date1" +%s 2>/dev/null) || return 1
  epoch2=$(date -d "$date2" +%s 2>/dev/null) || return 1
  echo $(( (epoch2 - epoch1) / 86400 ))
}

# Пытаемся загрузить JSON. Если не удалось — блок остаётся пустым.
if FOOTBALL_JSON="$(curl -fsS --connect-timeout 5 --max-time 10 "$FOOTBALL_API_URL" 2>/dev/null)"; then
  # Ищем последний завершённый матч Манчестер Юнайтед.
  LAST_MATCH_JSON="$(printf '%s' "$FOOTBALL_JSON" | jq -r \
    --arg team "Manchester United" \
    --arg today "$TODAY" \
    '[.matches[] | select((.team1 == $team or .team2 == $team) and (.date < $today) and (.score.ft != null))] | max_by(.date) // empty' 2>/dev/null)"
  
  # Ищем следующий запланированный матч.
  NEXT_MATCH_JSON="$(printf '%s' "$FOOTBALL_JSON" | jq -r \
    --arg team "Manchester United" \
    --arg today "$TODAY" \
    '[.matches[] | select((.team1 == $team or .team2 == $team) and (.date >= $today) and (.score.ft == null))] | min_by(.date) // empty' 2>/dev/null)"

  MANUTD_LINES=()

  # --- Обработка последнего матча: показываем, если прошло <= 2 дней. ---
  if [[ -n "$LAST_MATCH_JSON" ]]; then
    LAST_DATE="$(printf '%s' "$LAST_MATCH_JSON" | jq -r '.date')"
    LAST_TEAM1="$(printf '%s' "$LAST_MATCH_JSON" | jq -r '.team1')"
    LAST_TEAM2="$(printf '%s' "$LAST_MATCH_JSON" | jq -r '.team2')"
    LAST_SCORE1="$(printf '%s' "$LAST_MATCH_JSON" | jq -r '.score.ft[0]')"
    LAST_SCORE2="$(printf '%s' "$LAST_MATCH_JSON" | jq -r '.score.ft[1]')"

    DAYS_SINCE_LAST="$(days_between "$LAST_DATE" "$TODAY" 2>/dev/null || echo 999)"
    if (( DAYS_SINCE_LAST >= 0 && DAYS_SINCE_LAST <= 2 )); then
      # Определяем результат для Манчестер Юнайтед.
      MU_IS_HOME='no'
      [[ "$LAST_TEAM1" == "Manchester United" ]] && MU_IS_HOME='yes'

      MU_SCORE=-1
      OPP_SCORE=-1
      if [[ "$MU_IS_HOME" == 'yes' ]]; then
        MU_SCORE=$LAST_SCORE1
        OPP_SCORE=$LAST_SCORE2
      else
        MU_SCORE=$LAST_SCORE2
        OPP_SCORE=$LAST_SCORE1
      fi

      if (( MU_SCORE > OPP_SCORE )); then
        QUOTE="$(pick "${WIN_QUOTES[@]}")"
        EMOJI='🏆'
      elif (( MU_SCORE < OPP_SCORE )); then
        QUOTE="$(pick "${LOSS_QUOTES[@]}")"
        EMOJI='💔'
      else
        QUOTE="$(pick "${DRAW_QUOTES[@]}")"
        EMOJI='🤝'
      fi

      MANUTD_LINES+=("${EMOJI} <b>Последний матч МЮ:</b> ${LAST_TEAM1} ${LAST_SCORE1}–${LAST_SCORE2} ${LAST_TEAM2}")
      MANUTD_LINES+=("<i>${QUOTE}</i>")
    fi
  fi

  # --- Обработка следующего матча: показываем, если до него <= 3 дней. ---
  if [[ -n "$NEXT_MATCH_JSON" ]]; then
    NEXT_DATE="$(printf '%s' "$NEXT_MATCH_JSON" | jq -r '.date')"
    NEXT_TEAM1="$(printf '%s' "$NEXT_MATCH_JSON" | jq -r '.team1')"
    NEXT_TEAM2="$(printf '%s' "$NEXT_MATCH_JSON" | jq -r '.team2')"

    DAYS_UNTIL_NEXT="$(days_between "$TODAY" "$NEXT_DATE" 2>/dev/null || echo 999)"
    if (( DAYS_UNTIL_NEXT >= 0 && DAYS_UNTIL_NEXT <= 3 )); then
      NEXT_DATE_DISPLAY="$(date -d "$NEXT_DATE" +'%d.%m.%Y' 2>/dev/null || echo "$NEXT_DATE")"
      MANUTD_LINES+=("📅 <b>Следующий матч МЮ:</b> ${NEXT_TEAM1} — ${NEXT_TEAM2}, ${NEXT_DATE_DISPLAY}")
    fi
  fi

  # Собираем блок, если есть хотя бы одна строка.
  if (( ${#MANUTD_LINES[@]} > 0 )); then
    MANUTD_BLOCK="$(printf '%s\n' "${MANUTD_LINES[@]}")"
  fi
fi

# --- Moscow weather (Open-Meteo, no API key required) ---
WEATHER_JSON="$(curl -fsS --connect-timeout 6 --max-time 12 \
  'https://api.open-meteo.com/v1/forecast?latitude=55.7558&longitude=37.6173&current=temperature_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m&timezone=Europe%2FMoscow' 2>/dev/null || true)"
WEATHER_LINE='🌦 <b>Погода в Москве:</b> сейчас нет данных.'
if [[ -n "$WEATHER_JSON" ]]; then
  WEATHER_LINE="$(printf '%s' "$WEATHER_JSON" | jq -r '
    .current as $c |
    if ($c == null or $c.temperature_2m == null) then empty else
      ($c.weather_code // -1) as $w |
      (if $w == 0 then "ясно"
       elif $w <= 3 then "переменная облачность"
       elif $w == 45 or $w == 48 then "туман"
       elif $w >= 51 and $w <= 57 then "морось"
       elif $w >= 61 and $w <= 67 then "дождь"
       elif $w >= 71 and $w <= 77 then "снег"
       elif $w >= 80 and $w <= 82 then "ливень"
       elif $w == 85 or $w == 86 then "снегопад"
       elif $w >= 95 then "гроза"
       else "погодные условия уточняются" end) as $description |
      "🌦 <b>Погода в Москве:</b> \($description), \(($c.temperature_2m // 0) | round)°C (ощущается как \(($c.apparent_temperature // $c.temperature_2m // 0) | round)°C), ветер \(($c.wind_speed_10m // 0) | round) км/ч, осадки \($c.precipitation // 0) мм."
    end
  ' 2>/dev/null || true)"
  [[ -n "$WEATHER_LINE" ]] || WEATHER_LINE='🌦 <b>Погода в Москве:</b> сейчас нет данных.'
fi

# Random daily cat photo. If Cataas metadata is unavailable, use its direct random-cat URL.
CAT_ID="$(curl -fsS --connect-timeout 5 --max-time 10 'https://cataas.com/cat?json=true' 2>/dev/null | jq -r '._id // .id // empty' 2>/dev/null || true)"
if [[ -n "$CAT_ID" ]]; then CAT_URL="https://cataas.com/cat/${CAT_ID}"
else CAT_URL='https://cataas.com/cat?width=900'
fi
printf 'Cat image source: %s\n' "$CAT_URL"

TIP="$(pick "${TIPS[@]}")"
QUIP="$(pick "${QUIPS[@]}")"

# --- Work/rest cycle context ---
if [[ "$IS_WORK_DAY" == 'yes' ]]; then
  SHIFTS_LEFT=$((2-CYCLE_POS))
  if (( SHIFTS_LEFT == 0 )); then CYCLE_CONTEXT='Последняя смена из трёх. После неё — 3 выходных.'
  elif (( SHIFTS_LEFT == 1 )); then CYCLE_CONTEXT='Смена 2/3. Ещё одна — и на выходные.'
  else CYCLE_CONTEXT='Смена 1/3. Впереди ещё две смены.'
  fi
else
  OFF_LEFT=$((5-CYCLE_POS))
  if (( OFF_LEFT == 0 )); then CYCLE_CONTEXT='Последний выходной. Завтра снова на работу.'
  elif (( OFF_LEFT == 1 )); then CYCLE_CONTEXT='Второй выходной. Остался ещё один день свободы.'
  else CYCLE_CONTEXT='Первый выходной. Впереди ещё два дня.'
  fi
fi

# --- Football reminders (original schedule logic) ---
TOMORROW_POS=$(((CYCLE_POS+1)%6))
FOOTBALL_LINE=''
case "$DOW" in
  5) FOOTBALL_LINE='⚽ <b>Сегодня футбол в 19:00.</b> Выходить ~18:20.' ;;
  6)
    if (( TOMORROW_POS >= 3 )); then FOOTBALL_LINE='⚽ Завтра футбол 14:00–16:00.'
    else FOOTBALL_LINE='⚽ Завтра воскресенье, но рабочая смена — футбол пропускаешь.'; fi
    ;;
  7)
    if [[ "$IS_WORK_DAY" == 'no' ]]; then FOOTBALL_LINE='⚽ <b>Сегодня футбол 14:00–16:00.</b> Подъём в 12:00.'
    else FOOTBALL_LINE='⚽ Сегодня футбол пропускаешь (смена). Следующий — в пятницу.'; fi
    ;;
  4) FOOTBALL_LINE='⚽ Завтра футбол в 19:00. Готовь форму.' ;;
  1) FOOTBALL_LINE='⚽ До футбола в пятницу — 4 дня.' ;;
  2) FOOTBALL_LINE='⚽ До футбола в пятницу — 3 дня.' ;;
  3) FOOTBALL_LINE='⚽ До футбола в пятницу — 2 дня.' ;;
esac

if (( TOMORROW_POS < 3 )); then TOMORROW='рабочая смена'; else TOMORROW='выходной'; fi
TOMORROW_DOW=$(((DOW%7)+1))
TOMORROW_FOOTBALL=''
if (( TOMORROW_DOW == 5 )); then TOMORROW_FOOTBALL=$'\n⚽ Завтра футбол в 19:00.'
elif (( TOMORROW_DOW == 7 && TOMORROW_POS >= 3 )); then TOMORROW_FOOTBALL=$'\n⚽ Завтра футбол 14:00–16:00.'
fi
TOMORROW_DAY="$(date -d "$TODAY + 1 day" +%d)"
if [[ "$TOMORROW_DAY" == '01' ]]; then
  MONTH_END=$'\n\n🔧 <b>Конец месяца</b>: сделай коммит в репозиторий, чтобы GitHub не отключил расписание.'
else MONTH_END=''
fi

# --- Build the selected reminder ---
case "$MODE" in
  morning)
    if [[ "$IS_WORK_DAY" == 'yes' ]]; then HYPE="$(pick "${HYPE_WORK[@]}")"; BEER="$(pick "${BEER_WORK[@]}")"
    else HYPE="$(pick "${HYPE_OFF[@]}")"; BEER="$(pick "${BEER_OFF[@]}")"; fi
    MSG="$(pick "${GREETINGS[@]}")

📅 ${DATE_STR}
${CYCLE_CONTEXT}

${HYPE}

${FOOTBALL_LINE}

${MANUTD_BLOCK}

${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК"
    ;;
  afternoon)
    if [[ "$IS_WORK_DAY" == 'yes' ]]; then MID="$(pick "${AFTERNOON_WORK[@]}")"
    else MID="$(pick "${AFTERNOON_OFF[@]}")"; fi
    BEER="$(pick "${BEER_AFTERNOON[@]}")"
    MSG="$(pick "${AFTERNOON_OPENER[@]}")

📅 ${DATE_STR} — ${CYCLE_CONTEXT}

${MID}

${FOOTBALL_LINE}

${MANUTD_BLOCK}

${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК"
    ;;
  evening)
    if [[ "$IS_WORK_DAY" == 'yes' ]]; then BEER="$(pick "${BEER_EVENING_WORK[@]}")"
    else BEER="$(pick "${BEER_EVENING_OFF[@]}")"; fi
    EVENING_Q="$(pick "${EVENING_QUESTION[@]}")"
    MSG="$(pick "${EVENING_OPENER[@]}")

${EVENING_Q}

📅 ${DATE_STR} — ${CYCLE_CONTEXT}
Завтра — ${TOMORROW}.${TOMORROW_FOOTBALL}

${FOOTBALL_LINE}

${MANUTD_BLOCK}

${BEER}

__JOKE_BLOCK__

${WEATHER_LINE}

${TIP}

<i>${QUIP}</i>

⏰ ${NOW_HHMMSS} МСК${MONTH_END}"
    ;;
esac

# Pick a joke only if the COMPLETE photo caption remains within Telegram's limit.
# If the base reminder is already too long, the joke is omitted rather than truncated.
JOKE_BLOCK=''
if [[ "$(caption_fits "$MSG")" == 'yes' ]]; then
  for attempt in 1 2 3 4 5 6 7 8; do
    JOKE_RAW="$(curl -fsS --connect-timeout 5 --max-time 8 \
      'https://rzhunemogu.ru/api/randjson?CType=1' 2>/dev/null | jq -r '.content // empty' 2>/dev/null || true)"
    [[ -n "$JOKE_RAW" ]] || continue
    JOKE_ESCAPED="$(printf '%s' "$JOKE_RAW" | html_escape)"
    CANDIDATE_BLOCK=$'😄 <b>Шутка дня:</b>\n'"${JOKE_ESCAPED}"
    MSG_PREFIX="${MSG%%__JOKE_BLOCK__*}"
    MSG_SUFFIX="${MSG#*__JOKE_BLOCK__}"
    CANDIDATE_MSG="${MSG_PREFIX}${CANDIDATE_BLOCK}${MSG_SUFFIX}"
    if [[ "$(caption_fits "$CANDIDATE_MSG")" == 'yes' ]]; then
      JOKE_BLOCK="$CANDIDATE_BLOCK"
      MSG="$CANDIDATE_MSG"
      break
    fi
  done
fi
if [[ -z "$JOKE_BLOCK" ]]; then MSG="${MSG/__JOKE_BLOCK__/}"; fi

# Telegram text message limit: 4096 UTF-16 code units after HTML parsing.
TEXT_FITS="$(python3 - "$MSG" <<'PY_TEXT'
import html, re, sys
value = re.sub(r"</?[A-Za-z][^>]*>", "", sys.argv[1])
value = html.unescape(value)
print("yes" if len(value.encode("utf-16-le")) // 2 <= 4096 else "no")
PY_TEXT
)"
if [[ "$TEXT_FITS" != 'yes' ]]; then
  echo 'ERROR: generated message exceeds Telegram 4096-character text limit.' >&2
  exit 1
fi

# Send to each recipient. A failed photo never prevents the text fallback.
SEND_FAILED=0
for CHAT_ID in "${RECIPIENT_CHAT_IDS[@]}"; do
  if [[ "$(caption_fits "$MSG")" == 'yes' ]]; then
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" "$MSG"; then
      echo "Photo with caption failed for chat ${CHAT_ID}; trying text fallback." >&2
      if ! send_message_to_chat "$CHAT_ID" "$MSG"; then SEND_FAILED=1; fi
    fi
  else
    # The message is too long for a photo caption: send photo and full text separately.
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" ''; then
      echo "Photo failed for chat ${CHAT_ID}; continuing with text." >&2
    fi
    if ! send_message_to_chat "$CHAT_ID" "$MSG"; then SEND_FAILED=1; fi
  fi
done

if (( SEND_FAILED != 0 )); then
  echo 'ERROR: at least one recipient did not receive the text reminder.' >&2
  exit 1
fi
printf 'Reminder completed successfully. mode=%s test=%s\n' "$MODE" "$IS_TEST_RUN"
