#!/usr/bin/env bash
# Grok 읽기 전용 교차 리뷰 래퍼
# - 문서·lock·빌드 산출물·바이너리를 제외한 diff만 전달하고 Read 도구·최대 4턴으로 제한해 사용량을 줄임
# - 사용: grok-review.sh <repo> <range> [--risky-only]
#   예: grok-review.sh ~/dev/motioncom origin/main..origin/develop
# - 환경 변수:
#   GROK_REVIEW_MAX_BYTES: diff 최대 바이트(기본 200000; 초과 시 위험 경로만 재추출, 그래도 초과 시 exit 3)
#   GROK_REVIEW_MAX_TURNS: 최대 턴 수(기본 4)
#   GROK_REVIEW_EFFORT:    --effort 값(기본 low)
#   GROK_REVIEW_MODEL:     설정 시 -m 전달
# - 위치: 저장소 lib/, 설치 후 ~/agent/lib/grok-review.sh 로 호출함
set -euo pipefail

usage() {
  echo "사용법: $0 <repo> <range> [--risky-only]" >&2
}

REPO=""
RANGE=""
RISKY_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --risky-only)
      RISKY_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "알 수 없는 옵션: $1" >&2
      usage
      exit 2
      ;;
    *)
      if [[ -z "$REPO" ]]; then
        REPO="$1"
      elif [[ -z "$RANGE" ]]; then
        RANGE="$1"
      else
        echo "인자가 너무 많음: $1" >&2
        usage
        exit 2
      fi
      shift
      ;;
  esac
done

if [[ -z "$REPO" || -z "$RANGE" ]]; then
  usage
  exit 2
fi

if [[ ! -d "$REPO" ]] || ! git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
  echo "유효한 git 저장소가 아님: $REPO" >&2
  exit 2
fi

REPO="$(cd "$REPO" && pwd)"

MAX_BYTES="${GROK_REVIEW_MAX_BYTES:-200000}"
MAX_TURNS="${GROK_REVIEW_MAX_TURNS:-4}"
if [[ ! "$MAX_BYTES" =~ ^[0-9]+$ || ! "$MAX_TURNS" =~ ^[0-9]+$ ]]; then
  echo "GROK_REVIEW_MAX_BYTES·GROK_REVIEW_MAX_TURNS는 0 이상의 정수여야 함" >&2
  exit 2
fi

# 리뷰 제외 pathspec(문서·lock·축소 파일·이미지/바이너리·빌드 산출물)
EXCLUDES=(
  ':(exclude,glob,icase)**/*.md'
  ':(exclude,glob)docs/**'
  ':(exclude,glob)**/docs/**'
  ':(exclude,glob)**/package-lock.json'
  ':(exclude,glob)**/pnpm-lock.yaml'
  ':(exclude,glob)**/yarn.lock'
  ':(exclude,glob)**/poetry.lock'
  ':(exclude,glob)**/uv.lock'
  ':(exclude,glob)**/Cargo.lock'
  ':(exclude,glob)**/composer.lock'
  ':(exclude,glob)**/*.lock'
  ':(exclude,glob)**/*.min.*'
  ':(exclude,glob,icase)**/*.png'
  ':(exclude,glob,icase)**/*.jpg'
  ':(exclude,glob,icase)**/*.jpeg'
  ':(exclude,glob,icase)**/*.gif'
  ':(exclude,glob,icase)**/*.svg'
  ':(exclude,glob,icase)**/*.ico'
  ':(exclude,glob,icase)**/*.pdf'
  ':(exclude,glob,icase)**/*.woff'
  ':(exclude,glob,icase)**/*.woff2'
  ':(exclude,glob)dist/**'
  ':(exclude,glob)**/dist/**'
  ':(exclude,glob)build/**'
  ':(exclude,glob)**/build/**'
)

# 위험 경로 판별 정규식(대소문자 무시)
RISKY_RE='auth|login|session|permission|perm|role|security|token|passw|payment|pay|upload|user|account|guard|filter|interceptor|policy|acl|crypto|secret'

TMP_DIFF="$(mktemp)"
TMP_PROMPT="$(mktemp)"
TMP_OUT="$(mktemp)"
TMP_ERR="$(mktemp)"
cleanup() {
  rm -f "${TMP_DIFF:-}" "${TMP_PROMPT:-}" "${TMP_OUT:-}" "${TMP_ERR:-}"
}
trap cleanup EXIT

# 1. 기본 diff 생성 및 빈 변경 판정
git -C "$REPO" diff --no-color --unified=5 "$RANGE" -- . "${EXCLUDES[@]}" > "$TMP_DIFF"

DIFF_BYTES="$(wc -c < "$TMP_DIFF" | tr -d '[:space:]')"
if [[ "$DIFF_BYTES" -eq 0 ]]; then
  echo "리뷰 대상 변경 없음"
  exit 0
fi

FILES=()
while IFS= read -r f; do
  [[ -n "$f" ]] && FILES+=("$f")
done < <(git -C "$REPO" diff --name-only "$RANGE" -- . "${EXCLUDES[@]}")

# 2. --risky-only이거나 크기 한도 초과 시 위험 경로 파일만으로 diff 재생성함
if [[ "$RISKY_ONLY" -eq 1 || "$DIFF_BYTES" -gt "$MAX_BYTES" ]]; then
  RISKY_FILES=()
  for f in "${FILES[@]}"; do
    if printf '%s\n' "$f" | grep -qiE "$RISKY_RE"; then
      RISKY_FILES+=("$f")
    fi
  done

  if [[ "${#RISKY_FILES[@]}" -eq 0 ]]; then
    echo "위험 경로 변경 없음, 교차 리뷰 생략"
    exit 0
  fi

  git -C "$REPO" diff --no-color --unified=5 "$RANGE" -- "${RISKY_FILES[@]}" > "$TMP_DIFF"
  DIFF_BYTES="$(wc -c < "$TMP_DIFF" | tr -d '[:space:]')"
  if [[ "$DIFF_BYTES" -eq 0 ]]; then
    echo "리뷰 대상 변경 없음"
    exit 0
  fi

  if [[ "$DIFF_BYTES" -gt "$MAX_BYTES" ]]; then
    echo "grok-review: 위험 경로 diff 크기(${DIFF_BYTES}바이트)가 한도(${MAX_BYTES}바이트)를 초과함. 커밋 범위를 나누어 다시 실행하세요." >&2
    exit 3
  fi

  FILES=("${RISKY_FILES[@]}")
fi

FILE_COUNT="${#FILES[@]}"

# 3. 프롬프트 파일 작성
{
  printf '%s\n\n## 변경 파일\n' \
    "읽기 전용 교차 리뷰. 정확성 버그와 보안 문제(권한 우회, 인증·세션, 입력 검증, 개인정보 노출, 데이터 손실)만 보고. 스타일·이름·리팩터링 제안 금지. 최대 10건, 항목 형식 \`[높음|중간] 파일:줄 — 문제 — 실패 시나리오\`. diff만으로 판단이 어려울 때만 Read로 해당 파일을 최소한 읽음(외부·MCP 도구 호출 금지, 최대 ${MAX_TURNS}턴 제한이므로 Read는 최대 1회로 묶고 바로 최종 리뷰 출력). 문제 없으면 \"문제 없음\" 한 줄."
  for f in "${FILES[@]}"; do
    printf -- '- %s\n' "$f"
  done
  printf '\n## diff\n````diff\n'
  cat "$TMP_DIFF"
  printf '\n````\n'
} > "$TMP_PROMPT"

# 4. Grok 실행(-p와 --prompt-file은 CLI에서 상호 배타적이므로 --prompt-file 단독 사용함)
GROK_BIN="$(command -v grok 2>/dev/null || true)"
if [[ -z "$GROK_BIN" && -x "$HOME/.grok/bin/grok" ]]; then
  GROK_BIN="$HOME/.grok/bin/grok"
fi
if [[ -z "$GROK_BIN" ]]; then
  echo "grok 명령을 찾을 수 없음" >&2
  exit 1
fi

GROK_ARGS=(
  --prompt-file "$TMP_PROMPT"
  --cwd "$REPO"
  --output-format json
  --max-turns "$MAX_TURNS"
  --no-memory
  --no-subagents
  --disable-web-search
  --tools Read
  --permission-mode dontAsk
  --deny 'mcp__*'
  --deny 'context-mode__*'
)
GROK_ARGS+=(--effort "${GROK_REVIEW_EFFORT:-low}")
if [[ -n "${GROK_REVIEW_MODEL:-}" ]]; then
  GROK_ARGS+=(-m "$GROK_REVIEW_MODEL")
fi

set +e
"$GROK_BIN" "${GROK_ARGS[@]}" > "$TMP_OUT" 2> "$TMP_ERR"
GROK_RC=$?
set -e

# 5. 결과 파싱 및 사용량 요약 출력
if ! command -v jq >/dev/null 2>&1; then
  cat "$TMP_OUT"
  [[ -s "$TMP_ERR" ]] && cat "$TMP_ERR" >&2
  exit "$GROK_RC"
fi

if ! jq -e 'type == "object"' "$TMP_OUT" >/dev/null 2>&1; then
  cat "$TMP_OUT"
  [[ -s "$TMP_ERR" ]] && cat "$TMP_ERR" >&2
  if [[ "$GROK_RC" -ne 0 ]]; then
    exit "$GROK_RC"
  fi
  exit 1
fi

IN_TOK="$(jq -r '.usage.input_tokens // .usage.inputTokens // .usage.prompt_tokens // .input_tokens // .inputTokens // 0' "$TMP_OUT")"
CACHE_TOK="$(jq -r '.usage.cached_tokens // .usage.cached_read_tokens // .usage.cachedReadTokens // .usage.cache_read_tokens // .usage.cache_read_input_tokens // .usage.cached_input_tokens // .cached_tokens // 0' "$TMP_OUT")"
OUT_TOK="$(jq -r '.usage.output_tokens // .usage.outputTokens // .usage.completion_tokens // .output_tokens // .outputTokens // 0' "$TMP_OUT")"
TURNS="$(jq -r '.turns // .num_turns // .turn_count // .turnCount // .usage.turns // .usage.turnCount // .model_calls // .modelCalls // 0' "$TMP_OUT")"
COST_RAW="$(jq -r '
  if (.cost_usd // .total_cost_usd // .cost // .usage.cost_usd // .usage.total_cost_usd) != null then
    (.cost_usd // .total_cost_usd // .cost // .usage.cost_usd // .usage.total_cost_usd)
  elif (.cost_usd_ticks // .costUsdTicks // .usage.cost_usd_ticks // .usage.costUsdTicks) != null then
    ((.cost_usd_ticks // .costUsdTicks // .usage.cost_usd_ticks // .usage.costUsdTicks) / 10000000000)
  else
    0
  end
' "$TMP_OUT")"
COST_FMT="$(LC_ALL=C printf '%.4f' "$COST_RAW" 2>/dev/null || printf '%s' "$COST_RAW")"

IS_ERROR="$(jq -r '.is_error // false' "$TMP_OUT")"
if [[ "$IS_ERROR" == "true" ]]; then
  ERR_MSG="$(jq -r '(.error // .error_message // .stop_reason // "") | if . == "" then empty else . end' "$TMP_OUT" 2>/dev/null || true)"
  if [[ -z "$ERR_MSG" ]]; then
    ERR_MSG="$(jq -c 'del(.text)' "$TMP_OUT" 2>/dev/null || echo 'Grok 실행 오류')"
  fi
  printf 'grok-review: 입력 %s(캐시 %s) 출력 %s 토큰, 턴 %s, $%s, 파일 %s개, diff %s바이트\n' \
    "$IN_TOK" "$CACHE_TOK" "$OUT_TOK" "$TURNS" "$COST_FMT" "$FILE_COUNT" "$DIFF_BYTES" >&2
  echo "grok-review 오류: $ERR_MSG" >&2
  exit 1
fi

jq -r '.text // ""' "$TMP_OUT"

printf 'grok-review: 입력 %s(캐시 %s) 출력 %s 토큰, 턴 %s, $%s, 파일 %s개, diff %s바이트\n' \
  "$IN_TOK" "$CACHE_TOK" "$OUT_TOK" "$TURNS" "$COST_FMT" "$FILE_COUNT" "$DIFF_BYTES" >&2

exit "$GROK_RC"
