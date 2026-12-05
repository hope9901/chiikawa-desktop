# 🐾 치이카와 데스크톱 (ChiikawaDesktop)

![치이카와 데스크톱 소개 영상](docs/media/intro.gif)

---

## ✨ 무엇을 할 수 있나요?

- **창 위 & 바닥 산책**: 열려 있는 인터넷 창, 폴더 창 위와 화면 바닥을 돌아다닙니다. 낮은 창 턱은 폴짝 점프해서 올라가고, 창 옆면을 잡고 기어오르기도 합니다. (듀얼 모니터 간 이동 지원)
- **마우스 반응**:
  - **짧게 클릭**: 치이카와·모몽가는 제자리에서 울고, **하치와레·우사기는 노래를 부릅니다!** (노래 중 다시 클릭하면 멈춤)
  - **길게 누르거나 드래그**: 마우스에 대롱대롱 매달려 울면서 바둥거리고, 놓으면 떨어진 자리에서 발라당 넘어진 뒤 다시 걸어 다닙니다.
- **내 맘대로 설정**: 메뉴에서 **캐릭터 소환/휴식(최대 4명)**, **크기 조절(`아주 작게` ~ `아주 크게`)**, **시작프로그램 등록**을 설정할 수 있습니다. ([메뉴 여는 법](#️-메뉴-열기--시작프로그램-등록))

---

## 🚀 다운로드 및 설치 방법

원하시는 버전을 골라 다운로드하세요.
- **기본형 (`v1.5.9`)**: 순수 데스크톱 펫 (창 위 산책, 점프, 등반, 노래, 마우스 반응)
- **확장형 (`v2.0.0` · AI 연동 버전)**: 기본형 전체 기능 + **Claude Code · Antigravity · ChatGPT** 실시간 작업/완료/토큰 경고 연동, 1:1 캐릭터 매핑, 클릭 시 앱 열기, 노래 ON/OFF 토글

### 📥 기본형 다운로드 (`v1.5.9`)

| 운영체제 | 다운로드 | 비고 |
| --- | --- | --- |
| **Windows 10 / 11** (일반 PC) | [**ChiikawaDesktop-Windows-x64.exe**](https://github.com/hope9901/chiikawa-desktop/releases/latest/download/ChiikawaDesktop-Windows-x64.exe) | 대부분의 Windows PC는 이 파일 |
| **Windows 11** (ARM 노트북) | [ChiikawaDesktop-Windows-arm64.exe](https://github.com/hope9901/chiikawa-desktop/releases/latest/download/ChiikawaDesktop-Windows-arm64.exe) | Snapdragon 등 ARM 프로세서 PC |
| Windows (백신 때문에 실행이 안 될 때) | [ChiikawaDesktop-Windows-x64-portable.zip](https://github.com/hope9901/chiikawa-desktop/releases/latest/download/ChiikawaDesktop-Windows-x64-portable.zip) | 압축을 풀고 폴더 안의 `ChiikawaDesktop.exe` 실행 |
| **macOS 13 이상** | [**ChiikawaDesktop-macOS.dmg**](https://github.com/hope9901/chiikawa-desktop/releases/latest/download/ChiikawaDesktop-macOS.dmg) | Apple Silicon / Intel Mac 공용 ([zip 버전](https://github.com/hope9901/chiikawa-desktop/releases/latest/download/ChiikawaDesktop-macOS.zip)) |

### 🤖 확장형 다운로드 — AI 툴 연동 버전 (`v2.0.0`)

| 운영체제 | 다운로드 | 비고 |
| --- | --- | --- |
| **Windows 10 / 11** (일반 PC) | [**ChiikawaDesktop-Windows-x64.exe (v2.0.0)**](https://github.com/hope9901/chiikawa-desktop/releases/download/v2.0.0/ChiikawaDesktop-Windows-x64.exe) | 로컬 브릿지 & PowerShell Hook 내장 (Python 불필요) |
| **Windows 11** (ARM 노트북) | [ChiikawaDesktop-Windows-arm64.exe (v2.0.0)](https://github.com/hope9901/chiikawa-desktop/releases/download/v2.0.0/ChiikawaDesktop-Windows-arm64.exe) | Snapdragon 등 ARM 프로세서 PC |
| Windows (백신 때문에 실행이 안 될 때) | [ChiikawaDesktop-Windows-x64-portable.zip (v2.0.0)](https://github.com/hope9901/chiikawa-desktop/releases/download/v2.0.0/ChiikawaDesktop-Windows-x64-portable.zip) | 압축 해제 후 `ChiikawaDesktop.exe` 실행 |
| **macOS 13 이상** | [**ChiikawaDesktop-macOS.dmg (v2.0.0)**](https://github.com/hope9901/chiikawa-desktop/releases/download/v2.0.0/ChiikawaDesktop-macOS.dmg) | Apple Silicon / Intel 공용 ([zip 버전](https://github.com/hope9901/chiikawa-desktop/releases/download/v2.0.0/ChiikawaDesktop-macOS.zip)) |

> 💡 **v2.0.0 AI 연결 방법**: 앱 실행 시 로컬 브릿지(`127.0.0.1:47621`)가 자동 실행되며, Claude Code·Antigravity가 설치된 PC에서는 자동으로 연결됩니다. ChatGPT 웹 연동이나 수동 설정은 메뉴의 **`AI 툴 자동 연결 설정`** · **`AI 모델 ↔ 캐릭터 연결 설정`**에서 바로 변경할 수 있습니다. ([상세 가이드](https://github.com/hope9901/chiikawa-desktop/blob/v2/integrations/README.md))
> 모든 버전과 변경 내역은 [Releases 페이지](https://github.com/hope9901/chiikawa-desktop/releases)에서 볼 수 있습니다.
> 내 PC가 ARM인지 모르겠다면 `설정 → 시스템 → 정보 → 시스템 종류`를 확인해 주세요. *"x64 기반 프로세서"*라면 x64 파일을 받으면 됩니다.

---

### 🪟 Windows 10 / 11

**따로 설치할 필요가 없습니다.** exe 파일 하나에 프로그램, 캐릭터 이미지, 노래가 모두 들어 있고 .NET도 설치할 필요가 없습니다.

1. 위 표에서 **`ChiikawaDesktop-Windows-x64.exe`**를 다운로드합니다.
2. *(권장)* exe를 계속 둘 폴더로 옮겨 둡니다. 예: `C:\Users\<내 이름>\ChiikawaDesktop\` (시작프로그램 등록 시 이 위치가 기록됩니다.)
3. exe를 **더블클릭**하면 화면 아래쪽에 캐릭터가 나타납니다. 첫 실행은 준비 과정 때문에 몇 초 정도 걸릴 수 있습니다.

<details>
<summary><b>⚠️ "Windows의 PC 보호" 창이 뜨거나 실행이 막힐 때</b></summary>

- **"Windows의 PC 보호" (SmartScreen)**: 코드 서명이 없는 개인 프로젝트라서 뜨는 안내입니다. **`추가 정보` → `실행`**을 누르면 실행됩니다.
- **브라우저에서 다운로드가 차단될 때**: Edge/Chrome 다운로드 목록에서 `…` → **`유지`**(또는 `계속`)를 선택해 주세요.
- **Windows 11 "스마트 앱 컨트롤"이 차단할 때**: 스마트 앱 컨트롤이 켜져 있으면 서명되지 않은 앱이 차단될 수 있습니다. `Windows 보안 → 앱 및 브라우저 컨트롤 → 스마트 앱 컨트롤 설정`에서 상태를 확인해 주세요.
- **실행했는데 아무 반응이 없거나 캐릭터가 안 보일 때**: 이전 버전이 이미 실행 중일 수 있습니다. 새 버전은 *"이미 실행 중입니다"* 창을 띄우니 **예**를 눌러 새 버전으로 바꿔 주세요. 창이 뜨지 않으면 작업 관리자에서 `ChiikawaDesktop`으로 시작하는 프로세스를 모두 종료한 뒤 다시 실행해 주세요.
- **그래도 안 될 때**: 오류 창이 뜨거나 실행은 되는데 캐릭터가 안 보이면 `%LOCALAPPDATA%\ChiikawaDesktop` 폴더의 `startup.log`(실행 정보)와 `error.log`(오류가 있을 때만 생성)를 [Issues](https://github.com/hope9901/chiikawa-desktop/issues)에 첨부해 주세요. (**Win + R** → `%LOCALAPPDATA%\ChiikawaDesktop` 입력 → Enter로 폴더가 열립니다.)
</details>

<details>
<summary><b>🗑️ Windows에서 삭제하기</b></summary>

1. 시작프로그램으로 등록했다면 메뉴에서 **`시작프로그램 등록`** 체크를 먼저 해제합니다.
2. 메뉴에서 **`종료 (Quit)`**를 누른 뒤 `ChiikawaDesktop-Windows-x64.exe` 파일을 삭제합니다.
3. *(선택)* 설정과 임시 파일까지 지우려면 아래 폴더를 삭제합니다.
   - `%APPDATA%\ChiikawaDesktop` (설정)
   - `%LOCALAPPDATA%\ChiikawaDesktop` (실행·오류 로그)
   - `%TEMP%\.net\ChiikawaDesktop` (실행 시 풀린 리소스)
</details>

---

### 🍎 macOS

**따로 설치 프로그램을 실행할 필요가 없습니다.** Apple Silicon(M1~M4)과 Intel Mac 모두에서 실행되는 앱 하나입니다.

1. 위 표에서 **`ChiikawaDesktop-macOS.dmg`**를 다운로드해 더블클릭합니다.
2. 열린 창에서 **`ChiikawaDesktop`** 아이콘을 옆의 **`Applications`** 폴더로 끌어다 놓습니다.
   - zip 버전을 받았다면 압축을 풀고 `ChiikawaDesktop.app`을 `응용 프로그램(Applications)` 폴더로 옮기면 됩니다.
3. `응용 프로그램` 폴더(또는 Launchpad)에서 **`ChiikawaDesktop`**을 실행합니다.

<details>
<summary><b>⚠️ "확인되지 않은 개발자" 안내가 뜰 때</b></summary>

코드 서명/공증이 없는 개인 프로젝트라 처음 실행할 때 안내가 뜰 수 있습니다.
- **macOS 15 Sequoia 이상**: 안내 창을 닫고 `시스템 설정 → 개인정보 보호 및 보안` 아래쪽의 **"그래도 열기"**를 누른 뒤 다시 실행합니다.
- **macOS 13~14**: `ChiikawaDesktop.app`을 **마우스 우클릭 → 열기 → 열기**를 누릅니다.
- 그래도 열리지 않으면 터미널에서 아래 명령어를 실행한 뒤 다시 열어 주세요.
  ```bash
  xattr -cr /Applications/ChiikawaDesktop.app
  ```
</details>

---

### 🛠️ 소스 코드로 직접 빌드하기 (개발자용)

일반 사용자는 위의 다운로드 파일을 쓰면 됩니다. 코드를 수정하거나 직접 빌드하고 싶을 때만 아래 방법을 사용하세요.

- **macOS**: Xcode Command Line Tools(`xcode-select --install`)가 필요합니다. 터미널에서 아래 명령어를 입력하면 빌드 후 바로 실행됩니다. (`./build_app.sh`만 실행하면 유니버설 `ChiikawaDesktop.app`이 생성됩니다.)
  ```bash
  git clone https://github.com/hope9901/chiikawa-desktop.git
  cd chiikawa-desktop
  ./run_macos.sh
  ```
- **Windows**: [.NET 8 SDK](https://dotnet.microsoft.com/en-us/download/dotnet/8.0)가 필요합니다.
  1. 저장소를 `git clone`하거나 [Source code (zip)](https://github.com/hope9901/chiikawa-desktop/archive/refs/heads/main.zip)을 받아 압축을 풉니다.
  2. 폴더 안의 **`build_windows.bat`**을 더블클릭합니다.
     - .NET 8 SDK가 없으면 동의를 받은 뒤 WinGet으로 자동 설치합니다. (WinGet이 없으면 위 링크에서 직접 설치)
     - 빌드가 끝나면 `build_windows\ChiikawaDesktop.exe`(배포판과 같은 단일 exe)가 생성됩니다. PC가 ARM이면 ARM용으로 빌드됩니다.

---

## ⚙️ 메뉴 열기 & 시작프로그램 등록

**캐릭터를 우클릭**하면 메뉴가 열립니다. 메뉴 아이콘으로도 열 수 있습니다.
- **Windows**: 작업 표시줄 오른쪽 아래 트레이의 **ChiikawaDesktop 아이콘** (기본 프로그램 모양이며, 보이지 않으면 **`^`(숨겨진 아이콘 표시)**를 눌러 보세요.)
- **macOS**: 화면 오른쪽 위 메뉴바의 **🐾 아이콘**

메뉴의 **`시작프로그램 등록 (로그인 시 자동 실행)`**에 체크(`✓`)를 켜두면 컴퓨터를 켤 때마다 자동으로 나타납니다.
> 💡 Windows에서 등록한 뒤 exe 파일을 옮겼다면 체크를 껐다가 다시 켜 주세요.

---

## ⚖️ 저작권 안내 및 출처 (Copyright & Disclaimer)

본 프로젝트는 상업적 목적이 전혀 없는 **비영리 개인 팬 프로젝트(Non-profit Fan Project)**입니다.

1. **원작 캐릭터 저작권**
   - 본 프로그램에 등장하는 *치이카와(ちいかわ / Chiikawa)* 및 관련 캐릭터(치이카와, 하치와레, 우사기, 모몽가)의 모든 지식재산권과 저작권은 원작자 **나가노(Nagano / ナガノ)** 및 공식 권리자에게 있습니다.
   - 앱 구조 아이디어는 [ssskay/desktop-chiikawa-macos](https://github.com/ssskay/desktop-chiikawa-macos) (원작: CookieElmo)에서 영감을 받아 독자적인 코드로 재작성되었습니다.
  
2. **이미지(스프라이트) 제작 과정 및 출처**
   - 프로젝트 내 `assets/` 폴더의 캐릭터 모션 스프라이트 이미지들은 공식 게임이나 앱에서 추출한 리소스가 아니며, 팬 아트 레퍼런스를 바탕으로 오픈소스 AI 2D 스프라이트 생성 도구인 **[aldegad/sprite-gen](https://github.com/aldegad/sprite-gen)** 파이프라인을 활용하여 동작별로 직접 생성·후가공(배경 투명화 및 프레임 편집)하여 제작한 팬 메이드 이미지입니다.

3. **음원(Audio) 출처**
   - 캐릭터 클릭 시 재생되는 짧은 노래 음원은 아래 YouTube 영상에서 일부 구간을 추출·편집하여 사용하였습니다:
     - 하치와레(Hachiware) 노래: https://www.youtube.com/watch?v=dIt_N7yNTgk
     - 우사기(Usagi) 노래: https://www.youtube.com/watch?v=OTbKZrUi8L0

4. **권리자 삭제 요청 안내 (Takedown Policy)**
   - 원작자 또는 이미지·음원의 저작권 담당자께서 본 저장소나 리소스의 수정·삭제를 요청하시면 확인 즉시 해당 에셋 및 프로그램을 삭제·비공개 조치하겠습니다. (연락: [GitHub Issues](https://github.com/hope9901/chiikawa-desktop/issues))
