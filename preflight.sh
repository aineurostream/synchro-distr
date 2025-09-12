#!/usr/bin/env bash
set -euo pipefail

PROBLEMS=()
FIXES=()

say(){ echo -e "$*"; }
ok(){ say "✅ $*"; }
warn(){ say "⚠️ $*"; }
err(){ say "⛔ $*"; PROBLEMS+=("$*"); }

require_version(){
  local name="$1"; shift
  local cmd="$*"
  if ! out=$(bash -lc "$cmd" 2>/dev/null); then err "$name не найден или версия недоступна ($cmd)"; return 1; fi
  ok "$name: $(echo "$out" | head -n1)"
}

check_docker_toolkit(){
  say
  say "🧪 Проверка основных компонентов"
  require_version "Docker" "docker --version" || true
  if docker info >/dev/null 2>&1; then ok "Docker daemon запущен"; else err "Docker daemon не запущен"; FIXES+=("Запустите Docker: sudo service docker start"); fi
  if docker compose version --short >/dev/null 2>&1; then ok "Docker Compose: $(docker compose version --short)"; else err "Docker Compose plugin не найден"; FIXES+=("Установите Docker Compose plugin: https://docs.docker.com/compose/install/"); fi
  if docker run --rm --gpus all --entrypoint sh alpine:3.20 -c 'echo gpu-ok' >/dev/null 2>&1; then ok "NVIDIA Container Toolkit подключён (--gpus all работает)"; else err "NVIDIA Container Toolkit не настроен для Docker"; FIXES+=("Установите и подключите nvidia-container-toolkit: https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html"); fi
}

check_gpus_vram(){
  say
  say "🎛️ Проверка видеокарт и суммарной VRAM"
  if ! command -v nvidia-smi >/dev/null 2>&1; then err "nvidia-smi не найден (нужен драйвер NVIDIA)"; FIXES+=("Установите драйвер NVIDIA и перезагрузите систему"); return 0; fi
  if ! header=$(nvidia-smi 2>/dev/null); then err "nvidia-smi не запускается"; FIXES+=("Переустановите драйвер NVIDIA"); return 0; fi
  local drv="$(echo "$header" | grep -oE 'Driver Version: [0-9.]+' | awk '{print $3}' || true)"
  local cuda="$(echo "$header" | grep -oE 'CUDA Version: [0-9.]+' | awk '{print $3}' || true)"
  ok "Драйвер NVIDIA: ${drv:-неизв} | CUDA: ${cuda:-неизв}"
  local list
  if ! list=$(nvidia-smi --query-gpu=index,name,uuid,memory.total --format=csv,noheader,nounits 2>/dev/null); then err "Не удалось получить список GPU"; FIXES+=("Проверьте доступ к /dev/nvidia* и права"); return 0; fi
  local avail_total=0 avail_max=0 cnt=0
  while IFS=',' read -r idx name uuid vram; do
    [[ -z "${idx:-}" ]] && continue
    cnt=$((cnt+1))
    local mib=$(echo "$vram" | tr -dc '0-9')
    local gib=$((mib/1024))
    [ "$gib" -eq 0 ] && gib=1
    say "• GPU$idx: $(echo "$name" | xargs) | UUID=$(echo "$uuid" | xargs) | VRAM=${gib}GiB"
    avail_total=$((avail_total+gib))
    if (( gib>avail_max )); then avail_max=$gib; fi
  done <<< "$list"
  if (( cnt==0 )); then err "GPU не обнаружены"; FIXES+=("Проверьте подключение GPU и драйвер"); return 0; fi
  local reqs="${REQUIRED_VRAM:-}"
  if [[ -z "$reqs" ]]; then warn "REQUIRED_VRAM не задан; пример: REQUIRED_VRAM=\"20 4 4\""; return 0; fi
  local req_total=0 req_max=0
  for r in $reqs; do
    if [[ "$r" =~ ^[0-9]+$ ]]; then
      req_total=$((req_total+r))
      if (( r>req_max )); then req_max=$r; fi
    else
      warn "REQUIRED_VRAM содержит нецелое значение: $r (пропускаю)"
    fi
  done
  say "🧮 Требуется суммарно: ${req_total}GiB (REQUIRED_VRAM=\"$reqs\")"
  say "📦 Доступно суммарно: ${avail_total}GiB; самая большая карта: ${avail_max}GiB"
  if (( avail_total>=req_total )); then ok "Суммарной VRAM достаточно"; else err "Недостаточно суммарной VRAM: нужно ${req_total}GiB, есть ${avail_total}GiB"; FIXES+=("Добавьте/замените GPU или уменьшите набор моделей"); fi
  if (( req_max>avail_max )); then warn "Крупнейшая модель требует ${req_max}GiB, а максимум на одной карте ${avail_max}GiB; понадобится мульти-GPU/шардинг/квантование"; FIXES+=("Настройте распределение модели по нескольким GPU или используйте меньшую/квантованную модель"); fi
}

check_tools(){
  say
  say "🧰 Проверка инструментов"
  require_version "curl" "curl --version" || FIXES+=("Установите curl через пакетный менеджер")
  if which uv >/dev/null 2>&1; then require_version "uv" "uv --version" || true; else err "uv не найден"; FIXES+=("Установите uv: curl -Ls https://astral.sh/uv/install.sh | sh; затем добавьте в PATH"); fi
}

check_ports(){
say
say "🔌 Проверка портов"
if [[ $# -eq 0 ]]; then warn "Порты не переданы в check_ports"; return 0; fi
for p in "$@"; do
  [[ -z "${p:-}" ]] && { warn "Пустой порт, пропускаю"; continue; }
  local busy=""
  if command -v ss >/dev/null 2>&1; then busy="$(ss -H -lntp 2>/dev/null | awk -v P=":$p" '$4 ~ P"( |$)" {print}')" || true
  elif command -v lsof >/dev/null 2>&1; then busy="$(lsof -nP -iTCP:$p -sTCP:LISTEN 2>/dev/null | sed '1d')" || true
  else busy="$(netstat -ltnp 2>/dev/null | awk -v P=":$p" '$4 ~ P {print}')" || true
  fi
  if [[ -n "${busy:-}" ]]; then
    err "Порт $p занят"; FIXES+=("Освободите порт $p или измените его в .env")
  else
    ok "Порт $p свободен"
  fi
done
}

prepare_dirs(){
  say
  say "📦 Подготовка директорий"

  mkdir -p volumes/{llm_models,tts_models,tts_speakers,asr_models,licenses}
  ok "Директории созданы"
}

hf_download_file(){
  say
  say "📦 Подготовка модели для перевода"
  local repo="${LLAMA_REPOSITORY:-}"
  local file="${LLAMA_MODEL:-}"
  local rev="${LLAMA_REVISION:-}"
  local out="./volumes/llm_models"
  mkdir -p "$out"
  if [[ -z "$repo" || -z "$file" ]]; then say "⛔ LLAMA_REPOSITORY/LLAMA_MODEL не заданы"; return 1; fi
  if [[ -f "$out/$file" ]]; then say "✅ Модель уже загружена: $out/$file"; return 0; fi
  if [[ -n "${HF_TOKEN:-}" && -z "${HUGGINGFACE_HUB_TOKEN:-}" ]]; then export HUGGINGFACE_HUB_TOKEN="$HF_TOKEN"; fi
  say "⬇️ Скачиваю из HF: $repo :: $file → $out"
  if command -v uvx >/dev/null 2>&1; then
    if uvx --from huggingface-hub hf download "$repo" --include "$file" ${rev:+--revision "$rev"} --local-dir "$out"; then
      say "✅ Модель загружена: $out/$file"
    else
      err "⛔ Ошибка при загрузке модели"
    fi
  fi
}

show_summary(){
  say
  say "📋 Сводка"
  if (( ${#PROBLEMS[@]}==0 )); then say "🟢 Всё готово к запуску: make up"; exit 0; fi
  local i=1
  for m in "${PROBLEMS[@]}"; do say "$i) $m"; i=$((i+1)); done
  say "🛠️ Как исправить"
  # убираем дубликаты фиксов
  local seen=""
  for f in "${FIXES[@]}"; do
    if [[ "$seen" != *"|$f|"* ]]; then say "- $f"; seen="$seen|$f|"; fi
  done
  exit 1
}

say "🚀 Подготовка окружения"
[ -f ".env" ] && { say "📖 Загружаю .env"; set -a; . ./.env; set +a; } || warn ".env не найден (использую значения по умолчанию)"
check_docker_toolkit
check_gpus_vram
check_tools
check_ports "$PORT_VIEWER" "$PORT_API"
prepare_dirs
hf_download_file

show_summary