# xlsx4tvOS 0.1.0 — 많이 쓰는 기능 넣기

엑셀에서 많이 쓰는 기능의 구현률을 28% 에서 **103/139 = 74.1%** 로 올렸다. 세는 기준은 `mcp/features/xlsx.txt`(됨 ÷ (됨+일부+없음), 범위 밖은 뺌).

## 쓰는 법

- **F8**(⌘/Ctrl+H, 도구 막대 첫 단추) = 모든 기능. 왼쪽 묶음, 오른쪽 명령
- 첫 화면 → 진단 → **기능 시험 연결** = 맥의 MCP 가 기능 목록 엑셀대로 시험(기본 꺼짐, 켤 때마다 새 번호)

## 들어간 것

| 기능 | 자리 |
|---|---|
| 행·열·시트 넣기/지우기(수식이 따라감) | App/Core/Workbook.swift 와 그 확장 |
| 정렬·필터·중복 지우기·유효성·조건부 서식·표 | App/UI/SheetCommands.swift |
| 그림·도형·차트 | App/UI/SheetCommands.swift, Shared/Core/Chart.swift |
| 인쇄 설정·머리글·바닥글 | App/UI/SheetPrint.swift |
| csv 열기, PDF·CSV 내보내기, 서식 파일 | App/Core/SheetTemplates.swift |
| 계산 결함(XLOOKUP 등) 고침 | rust/argosheet |
| 모든 기능 창·색 고르기 | `Shared/UI/CommandSheet.swift` |
| 기능 시험 연결 | `Shared/App/TestPort.swift`, `Shared/App/Autopilot.swift` |

## 시험

공개판 v0.1.0-33. 시뮬레이터(tvOS 16.4) 전체 시험 402항목 통과, 실패 1. 기능 목록의 자동 시험 95개 모두 통과([실행 52258066283](https://github.com/sojubada/xlsx4tvOS/actions/runs/52258066283)). 실패 1은 오른쪽 단추 메뉴를 짧게 줄인 뒤 대본이 옛 이름(칸 색)을 찾던 것이라 대본만 고치고 같은 앱 코드로 공개했다. 리모컨 시험(XCUITest)도 통과.

**실제 애플TV, 실제 마이크로소프트 오피스에서는 아직 확인하지 못했다.** 저장한 파일은 python 라이브러리와 LibreOffice 로 열어 보았다.

## 기기에서 볼 것

- [ ] 행을 넣은 파일을 엑셀에서 열어 수식·차트가 맞는지
- [ ] 큰 표(4천 줄)에서 정렬·필터 속도
- [ ] 엑셀에서 조건부 서식·데이터 유효성이 그대로인지
- [ ] F8 창을 리모컨·키보드·마우스로 고르기
- [ ] 기능 시험 연결: 맥에서 닿는지(같은 공유기)

## 문제가 생기면

- 설치 되돌리기: 이전 릴리즈의 tipa. 저장은 여전히 사본이 기본이고, 덮어쓰면 `.bak` 이 남는다
- 코드 되돌리기: 이 판의 커밋을 되돌리면 된다. 기능 시험 연결만 빼려면 진단 화면의 단추 줄과 `TestPort.swift` 를 지운다
- 로그: `command | 이름 … ms=`(된 일) · `command refused | 이름 — 까닭`(못 한 일) · `test port | on/off/wrong pin`
