#!/usr/bin/env bash
# Telegram reminders with live Manchester United scores via API-Football.
# Time zone: Europe/Moscow. Keep BASE_DATE unchanged unless the shift cycle changes.
set -uo pipefail

BASE_DATE="2026-11-16"
REQUESTED_MODE="${1:-${FORCE_MODE:-auto}}"
REQUESTED_MODE="$(printf '%s' "$REQUESTED_MODE" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
[[ -n "$REQUESTED_MODE" ]] || REQUESTED_MODE="auto"

# Required runtime tools.
for command_name in curl jq python3 date awk; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'ERROR: required command is missing: %s\n' "$command_name" >&2
    exit 1
  fi
done

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" ]]; then
  echo 'ERROR: TELEGRAM_BOT_TOKEN is empty.' >&2
  exit 1
fi

# --- NEW: API-Football configuration ---
API_FOOTBALL_KEY="${API_FOOTBALL_KEY:-}"
if [[ -z "$API_FOOTBALL_KEY" ]]; then
  echo 'WARNING: API_FOOTBALL_KEY is not set. Manchester United news will be skipped.' >&2
fi
API_FOOTBALL_BASE="https://v3.football.api-sports.io"
MANUTD_TEAM_ID=33  # Persistent ID for Manchester United[reference:1]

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

MORNING_H="$(printf '%s 1\n' "$SEED" | awk '{ srand($1+$2); print 8+int(rand()*3) }')"
AFTERNOON_H="$(printf '%s 2\n' "$SEED" | awk '{ srand($1+$2); print 13+int(rand()*3) }')"
EVENING_H="$(printf '%s 3\n' "$SEED" | awk '{ srand($1+$2); print 20+int(rand()*2) }')"

printf 'Today: %s | MSK hour: %s | dow: %s | cycle_pos: %s | work: %s\n' "$TODAY" "$HOUR" "$DOW" "$CYCLE_POS" "$IS_WORK_DAY"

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
  morning|afternoon|evening) MODE="$REQUESTED_MODE" ;;
  test) MODE='morning'; IS_TEST_RUN='yes' ;;
  *) printf "ERROR: unknown mode '%s'.\n" "$REQUESTED_MODE" >&2; exit 2 ;;
esac

RECIPIENT_CHAT_IDS=()
if [[ "$IS_TEST_RUN" == 'yes' ]]; then
  if [[ -z "${TELEGRAM_TESTER_CHAT_ID:-}" ]]; then
    echo 'ERROR: test mode requires TELEGRAM_TESTER_CHAT_ID.' >&2; exit 1
  fi
  RECIPIENT_CHAT_IDS+=("$TELEGRAM_TESTER_CHAT_ID")
else
  [[ -n "${TELEGRAM_CHAT_ID:-}" ]] && RECIPIENT_CHAT_IDS+=("$TELEGRAM_CHAT_ID")
  [[ -n "${TELEGRAM_TESTER_CHAT_ID:-}" ]] && RECIPIENT_CHAT_IDS+=("$TELEGRAM_TESTER_CHAT_ID")
fi
if (( ${#RECIPIENT_CHAT_IDS[@]} == 0 )); then
  echo 'ERROR: no recipient chat ID is configured.' >&2; exit 1
fi

# Telegram API helpers.
send_message_to_chat() {
  local chat_id="$1" message="$2" response
  if ! response="$(curl -sS --connect-timeout 8 --max-time 25 \
      -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
      --data-urlencode "chat_id=${chat_id}" \
      --data-urlencode "text=${message}" \
      --data-urlencode 'parse_mode=HTML' 2>&1)"; then
    printf 'ERROR: sendMessage network error for chat %s: %s\n' "$chat_id" "$response" >&2; return 1
  fi
  if ! printf '%s' "$response" | jq -e '.ok == true' >/dev/null 2>&1; then
    printf 'ERROR: Telegram sendMessage rejected for chat %s: %s\n' "$chat_id" "$response" >&2; return 1
  fi
  printf 'Text message sent to chat %s.\n' "$chat_id"; return 0
}

send_photo_to_chat() {
  local chat_id="$1" photo_url="$2" caption="${3:-}" response
  if ! response="$(curl -sS --connect-timeout 8 --max-time 35 \
      -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendPhoto" \
      -F "chat_id=${chat_id}" -F "photo=${photo_url}" -F "caption=${caption}" \
      -F 'parse_mode=HTML' 2>&1)"; then
    printf 'WARNING: sendPhoto network error for chat %s: %s\n' "$chat_id" "$response" >&2; return 1
  fi
  if ! printf '%s' "$response" | jq -e '.ok == true' >/dev/null 2>&1; then
    printf 'WARNING: Telegram sendPhoto rejected for chat %s: %s\n' "$chat_id" "$response" >&2; return 1
  fi
  printf 'Photo message sent to chat %s.\n' "$chat_id"; return 0
}

pick() {
  local -a values=("$@"); local count=${#values[@]}
  (( count > 0 )) || return 1
  printf '%s' "${values[RANDOM % count]}"
}

html_escape() {
  python3 -c 'import html,sys; print(html.escape(sys.stdin.read(), quote=False), end="")'
}

caption_fits() {
  python3 - "$1" <<'PY_CAPTION'
import html, re, sys
value = re.sub(r"</?[A-Za-z][^>]*>", "", sys.argv[1])
value = html.unescape(value)
print("yes" if len(value.encode("utf-16-le")) // 2 <= 1024 else "no")
PY_CAPTION
}

# --- Date labels ---
DOW_NAMES=('Понедельник' 'Вторник' 'Среда' 'Четверг' 'Пятница' 'Суббота' 'Воскресенье')
MONTHS=('января' 'февраля' 'марта' 'апреля' 'мая' 'июня' 'июля' 'августа' 'сентября' 'октября' 'ноября' 'декабря')
DAY_NAME="${DOW_NAMES[$((DOW-1))]}"
MONTH_NAME="${MONTHS[$((MONTH_NUM-1))]}"
DATE_STR="${DAY_NAME}, ${DAY_NUM} ${MONTH_NAME}"

# --- Фразовые пулы (без изменений) ---
GREETINGS=( "☀️ Хорошего дня!" "🌅 Доброе утро, боец." "👋 Новый день — новые возможности." "☕ Утро. Кофе. Поехали." "🌞 Подъём — день уже начался." "🔥 Просыпайся, день ждёт." "🌤 С добрым утром. Ты справишься." "🎯 Утро. Ставим цели, идём вперёд." "🍳 Завтрак, кофе, план. Классика." "🚀 Поехали. День обещает быть интересным." )
HYPE_WORK=( "Смена не убежит. Ты тоже." "Ну что, вперёд. Работа ждёт." "Держись, брат. Ты знаешь, что делать." "Смена длинная. Ты — сильный. Всё сходится." "Соберись. Вечером будет за что себя похвалить." "Помни: работу работу, а голову включай." "Смена сегодня, пиво вечером. Приоритеты расставлены." "Ты уже делал это раньше. Сделаешь и сейчас." )
HYPE_OFF=( "Свобода! Не растранжирь её на диван целиком." "Три дня свободы. Начни с чего-то хорошего." "Выходной — это святое. Но и полезное никто не отменял." "Сделай сегодня хотя бы одно дело из списка. Остальное — потом." "Не обязательно быть продуктивным. Достаточно быть в порядке." "Выходной, а значит — ты сам решаешь, как его провести." "Позволь себе ничего не делать. Это тоже план." "Отдых — это не лень. Это инвестиция в следующую смену." )
BEER_WORK=( "Смена 09:00–21:00. Вечером заслужил холодное пиво. 🍺" "Работай, а холодное пиво вечером никуда не денется. 🍺" "Смена длинная, но пиво уже в холодильнике. 🍺" "Главное — дожить до вечера. Холодное пиво ждёт. 🍺" "Сегодня смена. А вечером — пиво. Приоритеты ясны. 🍺" "Работа — не волк, а пиво — холодное. 🍺" "Пиво вечером будет вкуснее, если смена пройдёт нормально. 🍺" "Ты на смене. Пиво — дома. Оно ждёт. 🍺" "Держись. Награда в холодильнике. 🍺" "Одна мысль на весь день: холодное пиво вечером. 🍺" )
BEER_OFF=( "День свободный. Холодное пиво уже ждёт. 🍺" "Выходной. Пиво — это план на день. 🍺" "Ничего не должен. Пиво открывается само. 🍺" "Сегодня можно и с утра, но лучше вечером. Пиво в холодильнике. 🍺" "Отдых — это святое. Пиво — его часть. 🍺" "День для себя. Начни с кофе, закончи пивом. 🍺" "Пиво в выходной — это не привычка, это ритуал. 🍺" "Холодное пиво сегодня ощущается особенно правильно. 🍺" "Свободный день. Пиво заслужил просто за то, что дожил. 🍺" "Выходной без пива — деньги на ветер. 🍺" )
AFTERNOON_OPENER=( "🌤 Дневной чек-ин." "🌥 Середина дня. Как ты?" "📋 Быстрая сверка на середину дня." "⏳ Половина дня позади." "🔎 Промежуточная проверка." "🎯 Дневной статус." "☕ Пауза на 30 секунд. Как дела?" "📞 Друг звонит узнать, как ты." )
AFTERNOON_WORK=( "Середина смены. Что осталось до конца?" "Смена в разгаре. Как продвигается?" "До конца смены ещё есть время. Всё под контролем?" "Что-то подотстало? Можно наверстать." "Проверь: ничего важного не забыл?" "Если устал — это нормально. Дыши." "Не забудь поесть по-человечески. Не только кофе." "Половина смены. Держи темп." )
AFTERNOON_OFF=( "Середина свободного дня. Что уже сделал?" "День идёт. Что осталось из планов?" "Успеваешь? Или уже пиво?" "Что-то сделал полезное? Хорошо. Что осталось?" "Половина выходного позади. Как оно?" "Не торопись. У тебя ещё весь день." "Если ничего не сделал — тоже вариант. Не кори себя." "Свободный полдень. Как хочешь его провести?" )
BEER_AFTERNOON=( "Пиво холодное? 🍺" "Пиво ещё в холодильнике? Пусть охлаждается. 🍺" "Не забудь: пиво на вечер. 🍺" "Холодное пиво — ждёт своего часа. 🍺" "Пиво не убежит. 🍺" "Проверь, что пиво в холодильнике. Это важно. 🍺" "До вечера далеко, но пиво уже ждёт. 🍺" "Мысль на вторую половину дня: пиво. 🍺" )
EVENING_OPENER=( "🌙 Итоги дня." "🌃 День закрывается." "🌌 Вечер. Время подвести черту." "📊 Что было — то было. Итоги." "🕯 Тихо, спокойно, подводим итоги." "🎬 Конец дня. Разбор полётов." "🍺 Вечер. Пиво. Разговор." "🌆 День закончился. Как он прошёл?" )
EVENING_QUESTION=( "Как прошло?" "Что сегодня удалось?" "Доволен днём?" "Что получилось, что нет?" "Какие выводы?" "Оцени день по десятибалльной." "Что бы сделал иначе?" "Что сегодня тебя порадовало?" )
BEER_EVENING_WORK=( "Смена подходит к концу — холодное пиво заслужено. 🍺" "Работа сделана, пиво — награда. 🍺" "Всё, рабочий день закрыт. Пиво. 🍺" "Ты дожил. Пиво ждёт. 🍺" "Смена закончилась, начинается пиво. 🍺" "Всё, отбой по работе. Открывай. 🍺" "Смена позади. Пиво — впереди. 🍺" "Ты выжил. Это уже повод. 🍺" )
BEER_EVENING_OFF=( "Пиво холодное? Тогда почему ещё не открыл. 🍺" "Выходной день — пиво заслужено. 🍺" "Вечер выходного. Пиво. И никаких дел. 🍺" "Расслабься, ты в выходном. Пиво уже холодное. 🍺" "Пиво? Пиво. 🍺" "Идеальный вечер: пиво и ничего не делать. 🍺" "Выходной вечер — это святое. Пиво открывай. 🍺" "Если не знаешь, что делать — открой пиво. 🍺" )
TIPS=( "💡 Не забивай весь вечер делами. Оставь час на себя." "💡 Сон — часть тренировки. Не жертвуй им." "💡 Если что-то тянется месяц — либо делай, либо вычеркни." "💡 Усталость — это не повод, а сигнал." "💡 Одну задачу — сделай сегодня. Одну — перенеси осознанно." "💡 20 минут тишины дают больше, чем 2 часа соцсетей." "💡 Ты не обязан быть продуктивным 24/7." "💡 Завтра новый день, не тяни туда хвосты." "💡 Сделал — отметь. Не сделал — забудь. Не тащи." "💡 Дыши глубже. Это бесплатно и работает." "💡 Вода. Просто выпей стакан воды." "💡 10 минут на воздухе полезнее часа в телефоне." "💡 Если перегруз — это сигнал, а не повод терпеть." "💡 Кофе после 16:00 — плохая идея." "💡 Улыбнись. Даже если никто не видит." )
QUIPS=( "Кстати, ты вообще молодец, что до этого дожил." "Если что — я в тебя верю. Не подведи." "Улыбнись хотя бы раз сегодня. Хотя бы мне." "Ты там как, вообще? Работаешь или страдаешь?" "Ты заслужил перерыв. Даже если не сделал ничего." "Напоминаю: ты не робот. Хотя иногда полезно." "Если всё идёт не по плану — это повод его поменять." "Не буду грузить. Просто напомнил, что ты красавчик." "Холодное пиво не бесконечное. Но пока есть." "Держись. Или не держись — главное не сдавайся." "Всё получится. Или не всё. Но что-то — точно." "Ты справляешься лучше, чем тебе кажется." )

# --- NEW: Manchester United quote pools ---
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

# --- NEW: API-Football helpers ---
api_football_get() {
  local endpoint="$1"
  curl -fsS --connect-timeout 6 --max-time 15 \
    -H "x-apisports-key: ${API_FOOTBALL_KEY}" \
    "${API_FOOTBALL_BASE}${endpoint}" 2>/dev/null
}

days_between() {
  local date1="$1" date2="$2"
  local epoch1 epoch2
  epoch1=$(date -d "$date1" +%s 2>/dev/null) || return 1
  epoch2=$(date -d "$date2" +%s 2>/dev/null) || return 1
  echo $(( (epoch2 - epoch1) / 86400 ))
}

# --- NEW: Build Manchester United block using API-Football ---
MANUTD_BLOCK=''
if [[ -n "$API_FOOTBALL_KEY" ]]; then
  MANUTD_LINES=()

  # 1. Live match score (if any)
  LIVE_JSON="$(api_football_get "/fixtures?team=${MANUTD_TEAM_ID}&live=all" || true)"
  if [[ -n "$LIVE_JSON" ]]; then
    LIVE_LINE="$(printf '%s' "$LIVE_JSON" | jq -r '
      .response[]? |
      select(.fixture.status.short == "1H" or .fixture.status.short == "HT" or .fixture.status.short == "2H" or .fixture.status.short == "ET" or .fixture.status.short == "P" or .fixture.status.short == "BT") |
      "🔴 <b>Идёт матч:</b> \(.teams.home.name) \(.goals.home // 0)–\(.goals.away // 0) \(.teams.away.name) ( \(.fixture.status.elapsed // 0)′ )"
    ' 2>/dev/null | head -n 1)"
    [[ -n "$LIVE_LINE" ]] && MANUTD_LINES+=("$LIVE_LINE")
  fi

  # 2. Last completed match (within 2 days)
  LAST_JSON="$(api_football_get "/fixtures?team=${MANUTD_TEAM_ID}&last=1" || true)"
  if [[ -n "$LAST_JSON" ]]; then
    LAST_DATE="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].fixture.date // empty' 2>/dev/null)"
    if [[ -n "$LAST_DATE" ]]; then
      # Extract date part only (YYYY-MM-DD)
      LAST_DATE_ONLY="${LAST_DATE%%T*}"
      DAYS_SINCE_LAST="$(days_between "$LAST_DATE_ONLY" "$TODAY" 2>/dev/null || echo 999)"
      if (( DAYS_SINCE_LAST >= 0 && DAYS_SINCE_LAST <= 2 )); then
        HOME_TEAM="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].teams.home.name')"
        AWAY_TEAM="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].teams.away.name')"
        HOME_GOALS="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].goals.home // 0')"
        AWAY_GOALS="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].goals.away // 0')"
        HOME_ID="$(printf '%s' "$LAST_JSON" | jq -r '.response[0].teams.home.id')"
        MU_SCORE=$(( HOME_ID == MANUTD_TEAM_ID ? HOME_GOALS : AWAY_GOALS ))
        OPP_SCORE=$(( HOME_ID == MANUTD_TEAM_ID ? AWAY_GOALS : HOME_GOALS ))

        if (( MU_SCORE > OPP_SCORE )); then QUOTE="$(pick "${WIN_QUOTES[@]}")"; EMOJI='🏆'
        elif (( MU_SCORE < OPP_SCORE )); then QUOTE="$(pick "${LOSS_QUOTES[@]}")"; EMOJI='💔'
        else QUOTE="$(pick "${DRAW_QUOTES[@]}")"; EMOJI='🤝'; fi

        MANUTD_LINES+=("${EMOJI} <b>Последний матч МЮ:</b> ${HOME_TEAM} ${HOME_GOALS}–${AWAY_GOALS} ${AWAY_TEAM}")
        MANUTD_LINES+=("<i>${QUOTE}</i>")
      fi
    fi
  fi

  # 3. Next match (within 3 days)
  NEXT_JSON="$(api_football_get "/fixtures?team=${MANUTD_TEAM_ID}&next=1" || true)"
  if [[ -n "$NEXT_JSON" ]]; then
    NEXT_DATE="$(printf '%s' "$NEXT_JSON" | jq -r '.response[0].fixture.date // empty' 2>/dev/null)"
    if [[ -n "$NEXT_DATE" ]]; then
      NEXT_DATE_ONLY="${NEXT_DATE%%T*}"
      DAYS_UNTIL_NEXT="$(days_between "$TODAY" "$NEXT_DATE_ONLY" 2>/dev/null || echo 999)"
      if (( DAYS_UNTIL_NEXT >= 0 && DAYS_UNTIL_NEXT <= 3 )); then
        NEXT_HOME="$(printf '%s' "$NEXT_JSON" | jq -r '.response[0].teams.home.name')"
        NEXT_AWAY="$(printf '%s' "$NEXT_JSON" | jq -r '.response[0].teams.away.name')"
        NEXT_DATE_DISPLAY="$(date -d "$NEXT_DATE_ONLY" +'%d.%m.%Y' 2>/dev/null || echo "$NEXT_DATE_ONLY")"
        MANUTD_LINES+=("📅 <b>Следующий матч МЮ:</b> ${NEXT_HOME} — ${NEXT_AWAY}, ${NEXT_DATE_DISPLAY}")
      fi
    fi
  fi

  if (( ${#MANUTD_LINES[@]} > 0 )); then
    MANUTD_BLOCK="$(printf '%s\n' "${MANUTD_LINES[@]}")"
  fi
fi

# --- Weather (Open-Meteo, unchanged) ---
WEATHER_JSON="$(curl -fsS --connect-timeout 6 --max-time 12 \
  'https://api.open-meteo.com/v1/forecast?latitude=55.7558&longitude=37.6173&current=temperature_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m&timezone=Europe%2FMoscow' 2>/dev/null || true)"
WEATHER_LINE='🌦 <b>Погода в Москве:</b> сейчас нет данных.'
if [[ -n "$WEATHER_JSON" ]]; then
  WEATHER_LINE="$(printf '%s' "$WEATHER_JSON" | jq -r '
    .current as $c |
    if ($c == null or $c.temperature_2m == null) then empty else
      ($c.weather_code // -1) as $w |
      (if $w == 0 then "ясно" elif $w <= 3 then "переменная облачность" elif $w == 45 or $w == 48 then "туман"
       elif $w >= 51 and $w <= 57 then "морось" elif $w >= 61 and $w <= 67 then "дождь"
       elif $w >= 71 and $w <= 77 then "снег" elif $w >= 80 and $w <= 82 then "ливень"
       elif $w == 85 or $w == 86 then "снегопад" elif $w >= 95 then "гроза"
       else "погодные условия уточняются" end) as $description |
      "🌦 <b>Погода в Москве:</b> \($description), \(($c.temperature_2m // 0) | round)°C (ощущается как \(($c.apparent_temperature // $c.temperature_2m // 0) | round)°C), ветер \(($c.wind_speed_10m // 0) | round) км/ч, осадки \($c.precipitation // 0) мм."
    end
  ' 2>/dev/null || true)"
fi

# --- Cat photo (unchanged) ---
CAT_ID="$(curl -fsS --connect-timeout 5 --max-time 10 'https://cataas.com/cat?json=true' 2>/dev/null | jq -r '._id // .id // empty' 2>/dev/null || true)"
if [[ -n "$CAT_ID" ]]; then CAT_URL="https://cataas.com/cat/${CAT_ID}"; else CAT_URL='https://cataas.com/cat?width=900'; fi

TIP="$(pick "${TIPS[@]}")"
QUIP="$(pick "${QUIPS[@]}")"

# --- Cycle context ---
if [[ "$IS_WORK_DAY" == 'yes' ]]; then
  SHIFTS_LEFT=$((2-CYCLE_POS))
  if (( SHIFTS_LEFT == 0 )); then CYCLE_CONTEXT='Последняя смена из трёх. После неё — 3 выходных.'
  elif (( SHIFTS_LEFT == 1 )); then CYCLE_CONTEXT='Смена 2/3. Ещё одна — и на выходные.'
  else CYCLE_CONTEXT='Смена 1/3. Впереди ещё две смены.'; fi
else
  OFF_LEFT=$((5-CYCLE_POS))
  if (( OFF_LEFT == 0 )); then CYCLE_CONTEXT='Последний выходной. Завтра снова на работу.'
  elif (( OFF_LEFT == 1 )); then CYCLE_CONTEXT='Второй выходной. Остался ещё один день свободы.'
  else CYCLE_CONTEXT='Первый выходной. Впереди ещё два дня.'; fi
fi

# --- Original football schedule logic ---
TOMORROW_POS=$(((CYCLE_POS+1)%6))
FOOTBALL_LINE=''
case "$DOW" in
  5) FOOTBALL_LINE='⚽ <b>Сегодня футбол в 19:00.</b> Выходить ~18:20.' ;;
  6) if (( TOMORROW_POS >= 3 )); then FOOTBALL_LINE='⚽ Завтра футбол 14:00–16:00.'; else FOOTBALL_LINE='⚽ Завтра воскресенье, но рабочая смена — футбол пропускаешь.'; fi ;;
  7) if [[ "$IS_WORK_DAY" == 'no' ]]; then FOOTBALL_LINE='⚽ <b>Сегодня футбол 14:00–16:00.</b> Подъём в 12:00.'; else FOOTBALL_LINE='⚽ Сегодня футбол пропускаешь (смена). Следующий — в пятницу.'; fi ;;
  4) FOOTBALL_LINE='⚽ Завтра футбол в 19:00. Готовь форму.' ;;
  1) FOOTBALL_LINE='⚽ До футбола в пятницу — 4 дня.' ;;
  2) FOOTBALL_LINE='⚽ До футбола в пятницу — 3 дня.' ;;
  3) FOOTBALL_LINE='⚽ До футбола в пятницу — 2 дня.' ;;
esac

if (( TOMORROW_POS < 3 )); then TOMORROW='рабочая смена'; else TOMORROW='выходной'; fi
TOMORROW_DOW=$(((DOW%7)+1))
TOMORROW_FOOTBALL=''
if (( TOMORROW_DOW == 5 )); then TOMORROW_FOOTBALL=$'\n⚽ Завтра футбол в 19:00.'
elif (( TOMORROW_DOW == 7 && TOMORROW_POS >= 3 )); then TOMORROW_FOOTBALL=$'\n⚽ Завтра футбол 14:00–16:00.'; fi
TOMORROW_DAY="$(date -d "$TODAY + 1 day" +%d)"
if [[ "$TOMORROW_DAY" == '01' ]]; then MONTH_END=$'\n\n🔧 <b>Конец месяца</b>: сделай коммит в репозиторий, чтобы GitHub не отключил расписание.'; else MONTH_END=''; fi

# --- Build reminder ---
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
    if [[ "$IS_WORK_DAY" == 'yes' ]]; then MID="$(pick "${AFTERNOON_WORK[@]}")"; else MID="$(pick "${AFTERNOON_OFF[@]}")"; fi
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
    if [[ "$IS_WORK_DAY" == 'yes' ]]; then BEER="$(pick "${BEER_EVENING_WORK[@]}")"; else BEER="$(pick "${BEER_EVENING_OFF[@]}")"; fi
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

# --- Joke & length checks (unchanged) ---
JOKE_BLOCK=''
if [[ "$(caption_fits "$MSG")" == 'yes' ]]; then
  for attempt in 1 2 3 4 5 6 7 8; do
    JOKE_RAW="$(curl -fsS --connect-timeout 5 --max-time 8 'https://rzhunemogu.ru/api/randjson?CType=1' 2>/dev/null | jq -r '.content // empty' 2>/dev/null || true)"
    [[ -n "$JOKE_RAW" ]] || continue
    JOKE_ESCAPED="$(printf '%s' "$JOKE_RAW" | html_escape)"
    CANDIDATE_BLOCK=$'😄 <b>Шутка дня:</b>\n'"${JOKE_ESCAPED}"
    MSG_PREFIX="${MSG%%__JOKE_BLOCK__*}"; MSG_SUFFIX="${MSG#*__JOKE_BLOCK__}"
    CANDIDATE_MSG="${MSG_PREFIX}${CANDIDATE_BLOCK}${MSG_SUFFIX}"
    if [[ "$(caption_fits "$CANDIDATE_MSG")" == 'yes' ]]; then JOKE_BLOCK="$CANDIDATE_BLOCK"; MSG="$CANDIDATE_MSG"; break; fi
  done
fi
if [[ -z "$JOKE_BLOCK" ]]; then MSG="${MSG/__JOKE_BLOCK__/}"; fi

TEXT_FITS="$(python3 - "$MSG" <<'PY_TEXT'
import html, re, sys
value = re.sub(r"</?[A-Za-z][^>]*>", "", sys.argv[1])
value = html.unescape(value)
print("yes" if len(value.encode("utf-16-le")) // 2 <= 4096 else "no")
PY_TEXT
)"
if [[ "$TEXT_FITS" != 'yes' ]]; then echo 'ERROR: message exceeds 4096 characters.' >&2; exit 1; fi

SEND_FAILED=0
for CHAT_ID in "${RECIPIENT_CHAT_IDS[@]}"; do
  if [[ "$(caption_fits "$MSG")" == 'yes' ]]; then
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" "$MSG"; then
      echo "Photo with caption failed for chat ${CHAT_ID}; trying text fallback." >&2
      if ! send_message_to_chat "$CHAT_ID" "$MSG"; then SEND_FAILED=1; fi
    fi
  else
    if ! send_photo_to_chat "$CHAT_ID" "$CAT_URL" ''; then echo "Photo failed for chat ${CHAT_ID}; continuing with text." >&2; fi
    if ! send_message_to_chat "$CHAT_ID" "$MSG"; then SEND_FAILED=1; fi
  fi
done

if (( SEND_FAILED != 0 )); then echo 'ERROR: at least one recipient did not receive the text reminder.' >&2; exit 1; fi
printf 'Reminder completed successfully. mode=%s test=%s\n' "$MODE" "$IS_TEST_RUN"
