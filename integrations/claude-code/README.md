# 🤖 Claude Code & MCP 연동 가이드 (ChiikawaDesktop)

ChiikawaDesktop이 실행 중일 때 `http://127.0.0.1:47621` 로컬 브릿지가 열리며, **Claude Code Hooks**와 **범용 MCP 서버** 두 가지 방식을 모두 지원합니다.

---

## 1. 기본 툴 ↔ 캐릭터 매핑 (B안)
- **Claude / Claude Code** → **하치와레 (`hachiware`)**
- **Gemini / Gemini CLI** → **치이카와 (`chiikawa`)**
- **GPT / ChatGPT / Codex** → **우사기 (`usagi`)**
- **기타 (`default`)** → **모몽가 (`momonga`)**

*(매핑 대상 캐릭터가 화면에 없으면 이벤트 수신 시 자동으로 소환됩니다. `spec/character_fsm.json`의 `agentIntegration`에서 변경 가능)*

---

## 2. Claude Code 자동 연동 (Hooks — 추천)

Hooks를 등록하면 Claude Code가 일을 시작/도구 실행/완료/승인 대기/토큰 한도 도달 시 **100% 자동으로** 하치와레의 모션과 말풍선이 바뀝니다.

### 원클릭 설치
```bash
python3 integrations/claude-code/install_claude_hooks.py
```

### 제거
```bash
python3 integrations/claude-code/install_claude_hooks.py --uninstall
```

### 자동 매핑되는 Claude Code 이벤트
| Claude Code Hook | 캐릭터 상태 | 에셋 폴더 | 설명 |
| --- | --- | --- | --- |
| `UserPromptSubmit`, `PreToolUse` | `WORK_ACTIVE` | `work/` | 공부/일하는 모션 |
| `Stop` | `WORK_COMPLETE` | `work_done/` | 완료 축하 후 기존 산책 복귀 |
| `PermissionRequest`, `Notification` | `WORK_WAIT` | `work_wait/` | 사용자 승인/확인 대기 |
| `StopFailure`, `PreCompact` | `WORK_LIMIT` | `work_limit/` | 토큰 한도·Rate Limit·컨텍스트 경고 |

---

## 3. MCP 서버로 연결하기 (Claude Code / Gemini CLI / Cursor / Codex 공용)

외부 패키지 설치 없이 Python 3 표준 라이브러리만으로 동작합니다.

```bash
claude mcp add chiikawa-desktop -- python3 /절대경로/chiikawa-desktop/integrations/mcp-server/chiikawa_mcp.py
```

제공되는 MCP 툴:
- `chiikawa_work_start`
- `chiikawa_work_complete`
- `chiikawa_wait_input`
- `chiikawa_token_warning`
- `chiikawa_status`

---

## 4. 바로 테스트해 보기 (`curl`)
ChiikawaDesktop이 실행 중일 때 터미널에서 아래 명령어로 각 상태를 바로 확인할 수 있습니다.

```bash
# 1. 작업 중 (하치와레 work/ 에셋)
curl -X POST http://127.0.0.1:47621/agent/event \
  -H "Content-Type: application/json" \
  -d '{"tool":"claude","state":"working"}'

# 2. 작업 완료 (하치와레 work_done/ 에셋 -> 4.5초 후 산책 복귀)
curl -X POST http://127.0.0.1:47621/agent/event \
  -H "Content-Type: application/json" \
  -d '{"tool":"claude","state":"complete"}'

# 3. 토큰 소진 경고 (하치와레 work_limit/ 에셋)
curl -X POST http://127.0.0.1:47621/agent/event \
  -H "Content-Type: application/json" \
  -d '{"tool":"claude","state":"limit"}'

# 4. Gemini 테스트 (치이카와 자동 소환 + work/ 에셋)
curl -X POST http://127.0.0.1:47621/agent/event \
  -H "Content-Type: application/json" \
  -d '{"tool":"gemini","state":"working"}'
```

> 💡 말풍선 문구는 캐릭터별 고정 대사표(`spec/character_fsm.json`의 `stateSpeeches`)에서만 나옵니다. 요청에 `message`를 넣어도 말풍선에는 표시되지 않습니다(긴 작업 설명 때문에 말풍선이 잘리는 문제 방지).
