# 🤖 AI 툴 연동 가이드 (Claude Code · Antigravity · ChatGPT)

ChiikawaDesktop은 로컬 브릿지(`http://127.0.0.1:47621`)를 통해 여러 AI 툴과 동시에 연동할 수 있습니다.  
메뉴바(`🐾`) 또는 캐릭터 우클릭 → **`AI 모델 ↔ 캐릭터 연결 설정`**에서 각 AI 툴을 원하는 캐릭터(또는 `연결 안 함`)로 자유롭게 지정할 수 있습니다.

| AI 툴 | 기본 담당 캐릭터 | 연동 방식 |
| --- | --- | --- |
| **Claude Code** | 하치와레 (`hachiware`) | 공식 Hooks (`~/.claude/settings.json`) + MCP 서버 |
| **Antigravity** | 치이카와 (`chiikawa`) | 공식 Hooks (`~/.gemini/config/hooks.json`) + MCP 서버 |
| **ChatGPT** | 우사기 (`usagi`) | Codex 공식 Hooks (`~/.codex/hooks.json`) + Chrome/Edge 확장프로그램 (`chatgpt.com`) + MCP 서버 |

> 🎵 **노래 기능 자동 규칙**: AI 툴이 연결되면 기본으로 노래 기능(음원 + 노래 모션)이 꺼집니다. 원하시면 메뉴의 **`노래 기능`**에서 언제든 다시 켤 수 있습니다.

---

## 1. Claude Code 연결
```bash
python3 integrations/claude-code/install_claude_hooks.py
```
- 제거: `python3 integrations/claude-code/install_claude_hooks.py --uninstall`

---

## 2. Antigravity 연결
```bash
python3 integrations/antigravity/install_antigravity_hooks.py
```
- `~/.gemini/config/hooks.json`에 `SessionStart`, `PreInvocation`, `PreToolUse(ask_question)`, `PostToolUse(ask_question)`, `Stop` 훅을 등록합니다.
- 제거: `python3 integrations/antigravity/install_antigravity_hooks.py --uninstall`

---

## 3. ChatGPT / Codex 연결

### A. Codex / ChatGPT 데스크톱 앱 (`~/.codex/hooks.json`)
```bash
python3 integrations/codex/install_codex_hooks.py
```
- `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, **`PermissionRequest` (`work_wait`)**, `Stop` 훅을 등록합니다. (앱 실행 시 `~/.codex` 폴더가 있으면 자동 등록됩니다.)
- 첫 실행 시 Codex가 훅 신뢰(Trust) 확인을 물으면 한 번 승인해 주세요.
- 제거: `python3 integrations/codex/install_codex_hooks.py --uninstall`

### B. ChatGPT 웹 (`chatgpt.com`)
1. Chrome / Edge / Brave / Arc 주소창에 `chrome://extensions` (Edge는 `edge://extensions`) 입력
2. 오른쪽 위 **개발자 모드(Developer mode)** 켜기
3. **압축해제된 확장 프로그램을 로드합니다 (Load unpacked)** 클릭
4. 이 저장소의 **`integrations/chatgpt-extension`** 폴더 선택
5. `https://chatgpt.com` 탭을 새로고침하면 바로 연결됩니다!
   - 답변 생성 중 → `work/`
   - 답변 완료 → `work_done/` (4.5초 후 산책 복귀)
   - 사용량/토큰 한도 경고 → `work_limit/`

### C. 기타 MCP 클라이언트 연결
```bash
CHIIKAWA_DEFAULT_TOOL=chatgpt python3 /절대경로/chiikawa-desktop/integrations/mcp-server/chiikawa_mcp.py
```
