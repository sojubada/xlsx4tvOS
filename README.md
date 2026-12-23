# xlsx4tvOS — 애플TV 계산 편집기

애플TV(tvOS 16.0 이상, 16.6 기준)에서 엑셀(xlsx) 파일을 열어 키보드·마우스로 고치고 저장하는 간단한 편집기입니다.
TrollStore 로 [릴리즈](https://github.com/sojubada/xlsx4tvOS/releases)의 `xlsx4tvOS.tipa` 주소를 넣어 설치합니다.

같은 짜임의 형제 앱: [docx4tvOS](https://github.com/sojubada/docx4tvOS) · [xlsx4tvOS](https://github.com/sojubada/xlsx4tvOS) · [pptx4tvOS](https://github.com/sojubada/pptx4tvOS)

## 할 수 있는 것

- 칸을 고르고 바로 치기, F2 로 고치기, 수식 입력(칸을 눌러 주소 넣기), 치는 즉시 모든 수식 다시 계산
- 1,234 · 50% · 2026-12-23 · ₩5000 을 치면 숫자 모양까지 맞춰 줌
- 여러 칸 고르기, 복사·붙이기(수식 참조 이동), 아래·오른쪽 채우기, 합계 넣기
- 굵게·글자 색·칸 색·정렬·테두리·숫자 모양·열 너비, 시트 전환, 찾기, 주소로 가기, 어두운 바탕
- 틀 고정·합친 칸·조건부 서식·차트·그림 보기

## 메모(의견 주고받기)

- **달기**: 고른 칸에 답니다. Shift+F2, ⌘/Ctrl+Alt+M, 도구 막대, 오른쪽 단추 메뉴.
- **쓰기**: 오른쪽 메모 목록 안의 칸에 바로 씁니다. 문서를 가리지 않으며, 쓰다가 Esc 로 문서를 둘러보고 F4 로 돌아와도 쓰던 글이 남고 처음 고른 자리에 달립니다. ⌘/Ctrl+Enter = 남기기.
- **목록**: F4. 문서 오른쪽에 작성자·날짜·답글과 함께 나란히 보입니다. 메모가 든 문서는 열 때 저절로 펼쳐집니다.
- 카드에서 Enter(리모컨 가운데) = 답글 · 해결 · 고치기 · 지우기 · 그 자리로 가기. 모두 되돌릴 수 있습니다.
- **저장 형식**: 엑셀 메모 그대로(답글이 이어지는 메모 `threadedComments`). 옛 엑셀에서도 보이도록 같은 내용을 노트로도 적음. 이미 있던 노트도 보고 고칠 수 있고, 답글을 달면 메모로 바뀜.
- 작성자 이름은 처음 달 때 한 번 묻고, 첫 화면 → 메모에 쓸 이름에서 바꿉니다.

## 열고 저장하는 곳

- **이 기기**: `/private/var/mobile/Documents/Office` (세 앱이 같이 씀). 만들 수 없으면 앱 안 폴더를 쓰고, 그때는 첫 화면에 "앱 안 폴더"라고 보입니다.
- **WebDAV · FTP**: 첫 화면 → 연결 추가. FTP 는 암호화하지 않는 일반 FTP 입니다.
- 저장하면 만든 바이트를 다시 열어 내용이 같은지 견준 뒤에만 씁니다. 덮어쓸 때는 새 파일을 다 올리고 크기를 확인한 다음 이전 것을 `.bak` 으로 옮깁니다.
- 45초마다 복구본을 남기고, 앱이 갑자기 꺼졌으면 첫 화면에 "복구"가 나옵니다.

## 조작

- 키보드: 도움말(F1)에 전체 단축키. 처음 켤 때 Ctrl·⌘·한/영 키를 한 번씩 눌러 키보드를 기억시킬 수 있습니다.
- 마우스: X1 중계기([Mouse4tvOS](https://github.com/sojubada/Mouse4tvOS))로 연결. 왼쪽 = 고르기·끌기, 두 번 = 고치기, 오른쪽 = 메뉴, 휠 = 넘기기.
- 리모컨: 재생/멈춤 = 도구 막대, 가운데 = 고치기, 메뉴 = 닫기.

## 아직 안 되는 것

- 행·열 넣기/지우기, 시트 추가, 차트 고치기는 아직 없습니다.
- 배열 수식 칸은 고칠 수 없게 막아 두었습니다. 매크로(xlsm)·옛 형식(xls)은 열지 못합니다.
- 엔진이 모르는 함수는 파일에 있던 값을 그대로 두고, 엑셀에서 열 때 다시 계산하게 표시합니다.

## 짜임

| 폴더 | 내용 |
|---|---|
| `Shared/` | 세 앱 공통: ZIP·XML·글 편집 코어, 키보드·마우스·포커스, WebDAV·FTP, 테마·첫 화면·저장. **원본은 docx4tvOS** 이고 `tools/sync-shared.sh` 로 나머지 둘에 복사합니다 |
| `App/` | 이 앱의 문서 코어(`Core`)와 화면(`UI`), 아이콘·새 문서 본(`Resources`) |
| `Tests/` | 코어 단위 시험(`swift test`, 리눅스 가능), 시뮬레이터 시나리오(`Tests/sim`) |

엔진: `rust/argosheet` — [sojubada/argo](https://github.com/sojubada/argo) 의 엑셀 뷰어 엔진(읽기·계산·그리기). 고치기는 `App/Core/Workbook.swift` 가 파일 안의 XML 을 직접 바꿉니다.

## 빌드

GitHub → Actions → build → Run workflow. `sim` 은 시뮬레이터에서 키보드·마우스·리모컨·WebDAV·FTP 를 실제로 시험하고, `device` 는 `.tipa` 를 만듭니다. `release` 를 켤 때만 공개됩니다.

## 출처와 라이선스

- 입력(키보드·마우스·포커스)·진단·WebDAV: sojubada/HWP4tvOS, sojubada/argo, sojubada/TV-safari 에서 옮김
- 아이콘: Tabler Icons (MIT) · 글꼴: Pretendard, 나눔명조 (SIL OFL 1.1)
