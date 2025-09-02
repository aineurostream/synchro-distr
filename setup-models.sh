#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ROOT}/.env"
[ -f "$ENV_FILE" ] && source "$ENV_FILE" || true

MODELS_DIR="${ROOT}/models"
LLAMA_DIR="${MODELS_DIR}/llama"
WHISPER_DIR="${MODELS_DIR}/whisper"
TTS_DIR="${MODELS_DIR}/tts"
mkdir -p "$LLAMA_DIR" "$WHISPER_DIR" "$TTS_DIR"

PROBLEMS=()
DOWN_OK=0
DOWN_SKIP=0
DOWN_FAIL=0

say()   { echo -e "$*"; }
ok()    { say "✅ $*"; }
warn()  { say "⚠️  $*"; }
err()   { say "⛔ $*"; PROBLEMS+=("$*"); }

need() {
  if ! command -v "$1" >/dev/null 2>&1; then err "Не найдено: $1"; return 1; fi
  ok "Найдено: $1 ($(command -v "$1"))"
}

download() { # url dest
  local url="$1" dest="$2"
  if [[ -f "$dest" ]]; then
    warn "Уже скачано, пропускаю: $(basename "$dest")"
    DOWN_SKIP=$((DOWN_SKIP+1))
    return 0
  fi
  say "⬇️  Скачиваю: $url"
  if curl -fL --retry 3 -C - -o "$dest" "$url"; then
    ok "Готово: $(basename "$dest")"
    DOWN_OK=$((DOWN_OK+1))
  else
    err "Ошибка скачивания: $url"
    DOWN_FAIL=$((DOWN_FAIL+1))
  fi
}

# --- Я.Диск: получение прямой ссылки href по публичной ссылке ---
urlencode() {
  python3 - <<'PY' "$1" 2>/dev/null || echo "$1"
import sys, urllib.parse
print(urllib.parse.quote(sys.argv[1], safe=''))
PY
}

resolve_yadisk_href() { # $1=public_link -> stdout href
  local pub="$1"
  local api="https://cloud-api.yandex.net/v1/disk/public/resources/download?public_key=$(urlencode "$pub")"
  # предпочитаем python на хосте; иначе однократный контейнер
  if command -v python3 >/dev/null 2>&1; then
    curl -fsSL "$api" | python3 - <<'PY'
import sys, json
data=json.load(sys.stdin)
print(data["href"])
PY
  else
    docker run --rm -i python:3.11-slim python - <<'PY' 2>/dev/null || exit 1
import sys, json
data=json.load(sys.stdin)
print(data["href"])
PY
  fi
}

say "📦 Подготовка каталогов для моделей"
ok "LLM:   $LLAMA_DIR"
ok "ASR:   $WHISPER_DIR"
ok "TTS:   $TTS_DIR"
say ""

need curl || true
need docker || true

# ====== Секция: LLaMA (GGUF) ======
say "🧠 LLaMA модели (llama.cpp)"

# Я.Диск ссылки
if [[ -n "${LLAMA_YADISK_LINKS:-}" ]]; then
  for pub in ${LLAMA_YADISK_LINKS}; do
    href="$(resolve_yadisk_href "$pub" || true)"
    if [[ -z "${href:-}" ]]; then
      err "Не удалось получить href по ссылке Я.Диск: $pub"
      continue
    fi
    fname="${href##*/}"
    fname="${fname%%\?*}"
    download "$href" "${LLAMA_DIR}/${fname}"
  done
else
  warn "Ссылки Я.Диск не заданы (LLAMA_YADISK_LINKS пусто)"
fi

# Hugging Face CLI в контейнере
if [[ -n "${LLAMA_HF_ENTRIES:-}" ]]; then
  for entry in ${LLAMA_HF_ENTRIES}; do
    IFS='|' read -r repo file rev <<< "$entry"
    if [[ -z "${repo:-}" || -z "${file:-}" ]]; then
      err "Запись HF некорректна: '$entry' (ожидаю repo|path|rev)"
      continue
    fi
    say "⬇️  HF: ${repo} :: ${file} ${rev:+(rev=$rev)}"
    if docker run --rm -e HF_TOKEN -v "${LLAMA_DIR}:/out" python:3.11-slim bash -lc \
      "pip -q install 'huggingface_hub[cli]>=0.22,<0.26' && huggingface-cli download ${repo} ${file} ${rev:+--revision $rev} --local-dir /tmp/hf && cp -f /tmp/hf/${file} /out/"; then
      ok "HF скачано: ${file}"
      DOWN_OK=$((DOWN_OK+1))
    else
      err "HF ошибка: ${repo} :: ${file}"
      DOWN_FAIL=$((DOWN_FAIL+1))
    fi
  done
else
  warn "HF записи не заданы (LLAMA_HF_ENTRIES пусто)"
fi

# Подсказка по имени файла для compose
if [[ -n "${LLAMA_MODEL_FILE:-}" && ! -f "${LLAMA_DIR}/${LLAMA_MODEL_FILE}" ]]; then
  warn "Файл, указанный в LLAMA_MODEL_FILE, пока не найден: ${LLAMA_MODEL_FILE}"
  say  "📝 Убедитесь, что в ${LLAMA_DIR}/ есть этот GGUF или поправьте переменную LLAMA_MODEL_FILE в .env"
fi

say ""

# ====== Секция: Whisper ======
say "🎙️ Whisper (ASR)"
if [[ -n "${WHISPER_REPO:-}" && -n "${WHISPER_FILES:-}" ]]; then
  for f in ${WHISPER_FILES}; do
    url="https://huggingface.co/${WHISPER_REPO}/resolve/main/${f}"
    download "$url" "${WHISPER_DIR}/${f}"
  done
else
  warn "WHISPER_REPO/WHISPER_FILES не заданы — пропускаю"
fi
say ""

# ====== Секция: Piper TTS ======
say "🗣️ Piper TTS"
if [[ -n "${TTS_URLS:-}" ]]; then
  for u in ${TTS_URLS}; do
    fname="${u##*/}"
    download "$u" "${TTS_DIR}/${fname}"
  done
else
  warn "TTS_URLS не заданы — пропускаю"
fi
say ""

# ====== Итог ======
TOTAL_SIZE="$(du -sh "${MODELS_DIR}" 2>/dev/null | cut -f1 || echo "?")"
say "📊 Итоги загрузки:"
say "   ✅ Успешно: $DOWN_OK"
say "   ↩️  Пропущено (уже было): $DOWN_SKIP"
say "   ❌ Ошибок: $DOWN_FAIL"
say "   💾 Размер каталога моделей: ${TOTAL_SIZE}"

if (( DOWN_FAIL == 0 )); then
  say "🟢 Модели готовы! Можно запускать: docker compose --env-file .env up -d"
  exit 0
else
  say ""
  say "🔴 Сводка проблем (${#PROBLEMS[@]}):"
  i=1; for m in "${PROBLEMS[@]}"; do say "  ${i}) $m"; i=$((i+1)); done
  say "💡 Проверьте токены/ссылки/доступ в интернет и перезапустите: ./scripts/setup-models.sh"
  exit 1
fi