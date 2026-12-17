#!/bin/bash
# 정기 ping: Claude Code로 '.' 한 번 실행해 사용량 구간 시작 시각을 맞춤
# 실행 시각은 launchd plist(install.sh --with-ping의 PING_TIMES)에서 지정함
# 토큰은 키체인(KEYCHAIN_SERVICES)에서 읽음. 저장소에 비밀값을 두지 않음

CLAUDE_BIN="${CLAUDE_BIN:-$HOME/.local/bin/claude}"
MODEL="${MODEL:-haiku}"
KEYCHAIN_SERVICES="${KEYCHAIN_SERVICES:-claude-ping-oauth claude-ping-oauth-2 claude-ping-oauth-3}"
PING_DRY_RUN="${PING_DRY_RUN:-0}"

if [[ "$PING_DRY_RUN" != "1" ]]; then
  [[ -x "$CLAUDE_BIN" ]] || CLAUDE_BIN="$(command -v claude || true)"
  if [[ -z "$CLAUDE_BIN" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] claude 실행 파일 없음"
    exit 127
  fi
fi

# launchd에서 USER가 비어 있을 수 있어 id -un 사용
ACCOUNT_NAME="$(id -un)"
FOUND_ANY=0
FINAL_RC=0

for svc in $KEYCHAIN_SERVICES; do
  OAUTH_TOKEN="$(security find-generic-password -a "$ACCOUNT_NAME" -s "$svc" -w 2>/dev/null || true)"
  if [[ -z "$OAUTH_TOKEN" ]]; then
    if [[ "$PING_DRY_RUN" == "1" ]]; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] dry-run: $svc 토큰 없음 (skip)"
    else
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] skip ($svc 없음)"
    fi
    continue
  fi

  FOUND_ANY=1
  if [[ "$PING_DRY_RUN" == "1" ]]; then
    unset OAUTH_TOKEN
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] dry-run: $svc 토큰 있음"
    continue
  fi

  # 반복 간 토큰이 남지 않고 프로세스 인자에 노출되지 않도록 명령 앞 변수 지정으로 전달함
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping start (claude, $MODEL, $svc)"
  CLAUDE_CODE_OAUTH_TOKEN="$OAUTH_TOKEN" "$CLAUDE_BIN" -p "." --model "$MODEL" 2>&1
  RC=$?
  unset OAUTH_TOKEN
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping done ($svc, exit=$RC)"

  if [[ "$RC" -ne 0 && "$FINAL_RC" -eq 0 ]]; then
    FINAL_RC="$RC"
  fi
done

# 등록된 토큰이 하나도 없으면 기존처럼 기본 로그인 상태로 1회 실행함
if [[ "$FOUND_ANY" -eq 0 ]]; then
  if [[ "$PING_DRY_RUN" == "1" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] dry-run: 등록된 토큰 없음 -> 기본 로그인으로 1회 실행 예정"
    exit 0
  fi
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping start (claude, $MODEL)"
  "$CLAUDE_BIN" -p "." --model "$MODEL" 2>&1
  FINAL_RC=$?
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] ping done (exit=$FINAL_RC)"
fi

exit "$FINAL_RC"
