#!/usr/bin/env bash
# agy 모델 선택: lib/agy-models.tsv의 용도 열 + 한도 캐시로 모델 1개를 고름
# 사용: agy-pick.sh <용도>   예: agy-pick.sh 구현-중
# 출력(1줄): <model>\t<근거: 용도·묶음·남은%>
# 규칙: 묶음 남은 양(5시간·주간 중 작은 값) 5% 미만=소진, 20% 미만=부족 표시.
#       소진이면 대체-1, 대체-2... 순서로 소진되지 않은 묶음의 모델을 고름(순서는 tsv에서 정함).
#       캐시가 없거나 30분 넘게 오래되면 한도 미확인으로 tsv 선택을 그대로 사용함.
#       tsv의 모델이 agy models 목록에 없으면 같은 묶음에서 가까운 모델로 자동 대체함(추론 수준 → 계열 → 버전 순).
#       목록을 조회하지 못하면 tsv 선택을 그대로 쓰고 "목록 미확인"을 근거에 표시함.
#       한도 캐시가 없거나 오래되면 agy "/usage"로 새로 받아 저장함(AGY_QUOTA_FILE을 지정하면 받지 않음).
#       구현-하·중은 한도가 여유로우면 한 단계 높은 용도의 모델을 고름(AGY_STEPUP=0이면 끔).
#       여유 = 5시간 50% 이상이고, 주간 남은 %가 초기화까지 남은 시간의 비율보다 10%p 이상 많음.
#       모든 묶음이 소진되면 "QUOTA\t<묶음별 상태>" 출력 후 종료 코드 3.
# 환경 변수: AGY_QUOTA_FILE(기본 ~/.cache/agy-quota.tsv), AGY_MODELS_FILE(기본 이 스크립트 옆 agy-models.tsv),
#            AGY_LIVE_FILE(시험용: agy models 대신 읽을 목록 파일)
# 종료 코드: 0 정상, 2 인자·파일 오류, 3 전체 소진
# 위치: 저장소 lib/, 설치 후 ~/agent/lib/agy-pick.sh 로 호출함
set -uo pipefail

[[ $# -ne 1 ]] && { echo "usage: $0 <용도>" >&2; exit 2; }
USE="$1"
SELF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MODELS="${AGY_MODELS_FILE:-$SELF_DIR/agy-models.tsv}"
QUOTA="${AGY_QUOTA_FILE:-$HOME/.cache/agy-quota.tsv}"
[[ -f "$MODELS" ]] || { echo "모델 목록 없음: $MODELS" >&2; exit 2; }

# 지금 사용 가능한 모델 id 목록(줄 단위). 조회 실패 시 빈 값
if [[ -n "${AGY_LIVE_FILE:-}" ]]; then LIVE="$(cat "$AGY_LIVE_FILE" 2>/dev/null)"
else LIVE="$(agy models 2>/dev/null </dev/null)"; fi
LIVE="$(printf '%s\n' "$LIVE" | tr -d '\r' | awk '$1 ~ /^(gemini|claude|gpt)-[a-z0-9._-]+$/ { print $1 }')"

# tsv에서 용도에 해당하는 첫 모델 id와 묶음을 반환(없으면 빈 값)
lookup_tsv() {
  # macOS awk는 한글 문자열 ==·split 비교가 부정확해 index()로 바이트 단위 일치를 확인함
  awk -F'\t' -v u="$1" '$1 !~ /^#/ && $1 != "id" && index("," $2 ",", "," u ",") { print $1 "\t" $3; exit }' "$MODELS"
}

# 사용 불가한 모델 id($1)·묶음($2)을 대신할 모델 id를 목록에서 고름(없으면 빈 값)
substitute() {
  printf '%s\n' "$LIVE" | awk -F'\t' -v want="$1" -v b="$2" '
    function level(id) {
      if (id ~ /-low$/) return 1
      if (id ~ /-medium$/) return 2
      if (id ~ /-high$/) return 3
      if (id ~ /-xhigh$/) return 4
      return 0 }
    function family(id) {
      sub(/-(low|medium|high|xhigh)$/, "", id); gsub(/-[0-9][0-9.]*/, "", id); return id }
    function version(id,  n, i, p, v, k) {
      n = split(id, p, "-"); v = 0; k = 1000
      for (i = 1; i <= n; i++) if (p[i] ~ /^[0-9][0-9.]*$/) { v += p[i] * k; k /= 100 }
      return v }
    function bundle(id) {
      if (id ~ /argon/) return "argon"
      return (id ~ /^gemini-/) ? "gemini" : "claude-gpt" }
    NR == FNR {
      if ($1 ~ /^#/ || $1 == "id") next
      if (index("," $2 ",", ",사용안함,")) { banned[$1] = 1; next }
      f = family($1); r = 50
      for (i = 1; i <= 9; i++) if (index("," $2 ",", ",대체-" i ",")) { r = i; break }
      if (!(f in rank) || r < rank[f]) rank[f] = r
      next }
    $1 != "" {
      id = $1
      if ((id in banned) || bundle(id) != b) next
      if ((id ~ /orchestrator/) != (want ~ /orchestrator/)) next
      d = level(id) - level(want); if (d < 0) d = -d
      f = family(id); r = (f == family(want)) ? 0 : ((f in rank) ? rank[f] : 90)
      score = d * 100 + r; v = version(id)
      if (best == "" || score < bs || (score == bs && v > bv)) { best = id; bs = score; bv = v } }
    END { if (best != "") print best }' "$MODELS" -
}

# 용도의 모델을 "id\t묶음\t대체 표시"로 반환. 사용할 수 있는 모델이 없으면 id를 "-"로 둠
lookup() {
  local row id bundle alt
  row="$(lookup_tsv "$1")"
  [[ -z "$row" ]] && return 0
  id="${row%%$'\t'*}"; bundle="${row#*$'\t'}"
  if [[ -z "$LIVE" ]]; then printf '%s\t%s\t%s\n' "$id" "$bundle" "·목록 미확인"; return 0; fi
  if printf '%s\n' "$LIVE" | grep -qxF -- "$id"; then printf '%s\t%s\t\n' "$id" "$bundle"; return 0; fi
  alt="$(substitute "$id" "$bundle")"
  printf '%s\t%s\t%s\n' "${alt:--}" "$bundle" "·$id 없음→자동 대체"
}

# 캐시 최종 수정 후 경과 초(macOS: stat -f, Linux/Git Bash: stat -c)
cache_age() {
  local m
  # GNU stat의 -f는 다른 뜻이라 엉뚱한 값을 출력하므로 -c를 먼저 시도함
  m="$(stat -c %Y "$QUOTA" 2>/dev/null || stat -f %m "$QUOTA" 2>/dev/null)" || return 1
  echo $(( $(date +%s) - m ))
}

# 묶음별 남은 %(5시간·주간 중 최소)와 초기화 시각을 "남은%\t초기화ISO"로 출력. 행이 없으면 빈 값
bundle_left() {
  awk -F'\t' -v b="$1" '
    { name = tolower($1)
      if (b=="gemini" && name !~ /gemini models/) next
      if (b=="argon" && name !~ /argon/) next
      if (b=="claude-gpt" && name !~ /claude/) next
      v = $3; sub(/%.*/, "", v); v = int(v + 0)  # 소수 %는 버림(bash 정수 비교용)
      if (!found || v < min) { min = v; reset = $4 }
      found = 1 }
    END { if (found) print min "\t" reset }' "$QUOTA"
}

# 캐시가 없거나 30분 넘게 오래되면 새로 받음. 형식이 맞을 때만 교체함
refresh_quota() {
  local out tmp
  out="$(MSYS_NO_PATHCONV=1 agy -p "/usage" 2>/dev/null </dev/null | tr -d '\r' | awk -F'\t' 'NF >= 3 && $3 ~ /^[0-9.]+%/')"
  [[ -n "$out" ]] || return 1
  mkdir -p "$(dirname "$QUOTA")" && tmp="$(mktemp "$QUOTA.XXXXXX")" || return 1
  printf '%s\n' "$out" > "$tmp" && mv -f "$tmp" "$QUOTA"
}

# Gemini 묶음의 한도가 남은 시간에 비해 여유로운지 판단함
gemini_ample() {
  local five week reset end left_pct
  five="$(awk -F'\t' 'tolower($1) ~ /gemini models/ && tolower($2) ~ /five hour/ { print int($3 + 0); exit }' "$QUOTA")"
  week="$(awk -F'\t' 'tolower($1) ~ /gemini models/ && tolower($2) ~ /weekly/ { print int($3 + 0) "\t" $4; exit }' "$QUOTA")"
  [[ -n "$five" && -n "$week" ]] || return 1
  reset="${week#*$'\t'}"; week="${week%%$'\t'*}"
  [[ -n "$reset" ]] || return 1
  end="$(date -u -d "$reset" +%s 2>/dev/null || date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$reset" +%s 2>/dev/null)" || return 1
  left_pct=$(( (end - $(date +%s)) * 100 / 604800 ))
  (( left_pct >= 0 && five >= 50 && week >= left_pct + 10 ))
}

PRIMARY="$(lookup "$USE")"
[[ -z "$PRIMARY" ]] && { echo "용도 없음: $USE (agy-models.tsv의 용도 열 확인)" >&2; exit 2; }

AGE=""; CACHE_OK=0
if [[ -f "$QUOTA" ]] && AGE="$(cache_age)" && (( AGE <= 1800 )); then CACHE_OK=1
elif [[ -z "${AGY_QUOTA_FILE:-}" ]] && refresh_quota; then CACHE_OK=1; fi

# 한도가 여유로우면 구현 모델을 한 단계 올림
UP=""
if (( CACHE_OK )) && [[ "${AGY_STEPUP:-1}" != 0 ]]; then
  case "$USE" in 구현-하) UP="구현-중" ;; 구현-중) UP="구현-상" ;; esac
  if [[ -n "$UP" ]] && gemini_ample; then
    UPROW="$(lookup "$UP")"
    case "$UPROW" in -*|"") ;; *) PRIMARY="$UPROW"; USE="$USE·여유→$UP 모델" ;; esac
  fi
fi


# 후보 순서: 용도 모델 → 대체-1 → 대체-2 → ... (tsv에 있는 대체-N 전부)
CANDS="$PRIMARY"
# 구현-상은 Argon 부족·소진 시 대체 순서 전에 구현-중 모델로 한 단계 내려감
STEPDOWN=""
[[ "$USE" == "구현-상" ]] && STEPDOWN="$(lookup "구현-중")"
[[ -n "$STEPDOWN" ]] && CANDS="$CANDS"$'\n'"$STEPDOWN"
for n in 1 2 3 4 5 6 7 8 9; do
  c="$(lookup "대체-$n")"
  [[ -n "$c" ]] && CANDS="$CANDS"$'\n'"$c"
done

STATUS=""; FIRST=1; TRIED=" "
while IFS=$'\t' read -r id bundle swap; do
  [[ -z "$id" ]] && continue
  # 묶음에 쓸 수 있는 모델이 없으면 다음 후보로 넘어감
  if [[ "$id" == "-" ]]; then
    case "$STATUS" in *"$bundle 사용 가능 모델 없음"*) ;; *) STATUS="$STATUS$bundle 사용 가능 모델 없음 " ;; esac
    FIRST=0; continue
  fi
  if (( ! CACHE_OK )); then
    printf '%s\t%s\n' "$id" "${USE}·${STATUS}$bundle·한도 미확인(캐시 없음 또는 30분 초과)$swap"
    exit 0
  fi
  case "$TRIED" in *" $bundle "*) continue ;; esac
  TRIED="$TRIED$bundle "
  info="$(bundle_left "$bundle")"
  if [[ -z "$info" ]]; then
    left="미확인"; state="unknown"
  else
    left="${info%%$'\t'*}"; reset="${info#*$'\t'}"
    if (( left < 5 )); then state="exhausted"
    elif (( left < 20 )); then state="low"
    else state="ok"; fi
  fi
  # 구현-상 1순위 묶음이 부족(20% 미만)이면 구현-중으로 내려감
  if (( FIRST )) && [[ -n "$STEPDOWN" && "$state" == "low" ]]; then
    # 구현-중이 같은 묶음이어도 건너뛰지 않도록 시도 기록을 지움
    STATUS="$STATUS$bundle ${left}% 부족 "; FIRST=0; TRIED=" "; continue
  fi
  if [[ "$state" == "exhausted" ]]; then
    STATUS="$STATUS$bundle ${left}%(초기화 $reset) "; FIRST=0
    continue
  fi
  if [[ "$state" == "unknown" ]]; then note="$bundle 한도 미확인"
  elif [[ "$state" == "low" ]]; then note="$bundle 남은 ${left}% 부족"
  else note="$bundle 남은 ${left}%"; fi
  if (( FIRST )); then
    printf '%s\t%s\n' "$id" "${USE}·$note$swap"
  else
    printf '%s\t%s\n' "$id" "${USE}·${STATUS}소진→대체·$note$swap"
  fi
  exit 0
done <<< "$CANDS"

printf 'QUOTA\t%s\n' "$STATUS"
exit 3
