# 🎨 AI 에이전트 연동용 캐릭터 에셋 규격 가이드

AI 툴(Claude Code, Gemini, GPT/Codex 등)과 연동될 때 캐릭터가 표시하는 4가지 상태의 에셋 규격입니다.  
현재 각 폴더에 들어 있는 `0.png ~ 3.png`는 테스트용 **임시(Placeholder) 에셋**이며, 같은 폴더에 같은 파일명으로 덮어쓰기만 하면 코드 수정 없이 바로 반영됩니다.

---

## 1. 기본 규격 (기존 스프라이트와 동일)
- **해상도**: `256 x 256 px`
- **포맷**: `RGBA 32-bit PNG` (투명 배경 필수)
- **기준점 (Pivot)**: **바닥 중앙 (`x = 50%`, `y = bottom`)** — 캐릭터 발바닥이 이미지 하단에 닿도록 배치해야 창 위/바닥에 딱 붙어 보입니다.
- **파일명**: `0.png`, `1.png`, `2.png`, `3.png` (오름차순 번호, 2~6장 자유롭게 가능)

---

## 2. 상태별 폴더 경로 및 추천 모션

각 캐릭터 폴더(`assets/hachiware/`, `assets/chiikawa/`, `assets/usagi/`, `assets/momonga/`) 아래에 다음 4개 폴더가 사용됩니다.

| 상태 (FSM) | 폴더명 | 기본 FPS | 재생 방식 | 추천 모션 / 연출 |
| --- | --- | --- | --- | --- |
| **작업/공부 중** (`WORK_ACTIVE`) | `work/` | `8 FPS` | 무한 루프 | 노트북 타이핑, 책상에서 필기/공부, 집중해서 메모하는 모습 |
| **작업 완료** (`WORK_COMPLETE`) | `work_done/` | `10 FPS` | `4.5초` 후 일반 산책 복귀 | 만세, 반짝반짝 기뻐하기, 완료 깃발 흔들기 |
| **입력/승인 대기** (`WORK_WAIT`) | `work_wait/` | `6 FPS` | 무한 루프 | 고개 갸웃, 손들고 부르기, 확인 기다리는 모습 |
| **토큰/한도 경고** (`WORK_LIMIT`) | `work_limit/` | `8 FPS` | `10초` (또는 클릭 해제) 후 복귀 | 배터리 방전, 땀 흘리며 지쳐 쓰러짐, 경고 표지판 들기 |

> 💡 **팁**: 특정 폴더를 비워 두면 앱이 자동으로 기존 `idle/` 또는 `cry_click/` 에셋으로 안전하게 폴백(fallback)하므로, 캐릭터 1명씩 천천히 교체해도 문제가 없습니다.

---

## 3. 기본 툴 ↔ 캐릭터 매핑 (`spec/character_fsm.json`)
`spec/character_fsm.json`의 `agentIntegration.toolCharacterMapping`에서 언제든 변경할 수 있습니다.

- `claude` / `claude-code` → **하치와레 (`hachiware`)**
- `gemini` / `gemini-cli` → **치이카와 (`chiikawa`)**
- `gpt` / `chatgpt` / `codex` → **우사기 (`usagi`)**
- 기타 (`default`) → **모몽가 (`momonga`)**

---

## 4. 교체 후 적용 방법
- **macOS**: 새 PNG를 `assets/<캐릭터>/<상태폴더>/`에 덮어쓴 뒤 `./build_app.sh`로 앱 번들을 다시 빌드하고 재실행합니다.
- **Windows**: `build_windows.bat`을 실행하거나 GitHub Actions로 다시 빌드합니다.
