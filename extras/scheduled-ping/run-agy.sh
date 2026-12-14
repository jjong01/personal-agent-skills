#!/bin/bash
# 정기 ping: Antigravity CLI(agy)로 '.' 한 번 실행해 사용량 구간 시작 시각을 맞춤
# 실행 시각은 launchd plist(install.sh --with-ping의 PING_TIMES)에서 지정함

AGY_BIN="${AGY_BIN:-/opt/homebrew/bin/agy}"
MODEL="${MODEL:-}"
PRINT_TIMEOUT="${PRINT_TIMEOUT:-120s}"
PING_DRY_RUN="${PING_DRY_RUN:-0}"

[[ -x "$AGY_BIN" ]] || AGY_BIN="$(command -v agy || true)"
if [[ -z "$AGY_BIN" ]]; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] agy 실행 파일 없음"
  exit 127
fi

# agy models 출력에서 Gemini 공용 Low 후보 목록 생성(우선순위: Flash → Hydrogen → Neon → Carbon → 기타)
select_candidates() {
  local out rc
  out="$("$AGY_BIN" models 2>/dev/null)"
  rc=$?
  if [[ $rc -ne 0 ]]; then
    return $rc
  fi
  printf '%s\n' "$out" | awk '
    {
      gsub(/\r/, "")
      if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^Fetching/) next
      low = tolower($0)
      if (low ~ /orchestrator|claude|gpt|argon/) next
      if (low !~ /gemini/) next
      if (low !~ /\(low\)/ && low !~ /-low([[:space:]]|$)/) next

      # 출력에 --model id가 있으면 우선 사용, 없으면 표시 이름을 id로 변환함
      if ($1 ~ /^[a-z0-9][a-z0-9._-]*-[a-z0-9._-]+$/) {
        id = $1
      } else {
        id = low
        gsub(/[()]/, "", id)
        gsub(/[[:space:]]+/, "-", id)
        gsub(/^-|-$/, "", id)
      }
      if (id == "") next

      if (low ~ /flash/) p = 1
      else if (low ~ /hydrogen/) p = 2
      else if (low ~ /neon/) p = 3
      else if (low ~ /carbon/) p = 4
      else p = 5

      cnt[p]++
      list[p, cnt[p]] = id
    }
    END {
      for (p = 1; p <= 5; p++) {
        for (i = 1; i <= cnt[p]; i++) print list[p, i]
      }
    }'
}

if [[ -n "$MODEL" ]]; then
  CANDS="$MODEL"
else
  CANDS="$(select_candidates)"
  SEL_RC=$?
  if [[ $SEL_RC -ne 0 ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] agy models 조회 실패 (exit=$SEL_RC)"
    exit 1
  fi
  if [[ -z "$CANDS" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] 사용 가능한 Gemini Low 모델 없음"
    exit 1
  fi
fi

CAND1="$(printf '%s\n' "$CANDS" | sed -n '1p')"
CAND2="$(printf '%s\n' "$CANDS" | sed -n '2p')"

if [[ "$PING_DRY_RUN" == "1" ]]; then
  echo "selected=$CAND1"
  [[ -n "$CAND2" ]] && echo "fallback=$CAND2"
  exit 0
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping start (agy, $CAND1)"
"$AGY_BIN" -p "." --model "$CAND1" --print-timeout "$PRINT_TIMEOUT" 2>&1
RC=$?

# 첫 후보 실패 시 다음 후보로 최대 1회 재시도함
if [[ $RC -ne 0 && -n "$CAND2" ]]; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping retry (agy, $CAND2, prev_exit=$RC)"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping start (agy, $CAND2)"
  "$AGY_BIN" -p "." --model "$CAND2" --print-timeout "$PRINT_TIMEOUT" 2>&1
  RC=$?
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping done (exit=$RC)"
exit "$RC"
