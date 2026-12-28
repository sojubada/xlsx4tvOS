import zipfile
import os, sys, openpyxl
o = sys.argv[1]
def ck(n, f):
    try: r = f()
    except Exception as e: r = False; n += f" — {e}"
    print("PASS" if r else "FAIL", n)
c = lambda p, v=False: openpyxl.load_workbook(p, data_only=v)
E = f"{o}/files/1-sample (편집).xlsx"
ck("친 숫자", lambda: c(E)["예산"]["B2"].value == 2000)
ck("수식 유지", lambda: c(E)["예산"]["E2"].value == "=SUM(B2:D2)")
ck("파일에 적힌 새 계산값", lambda: c(E, True)["예산"]["E2"].value == 4550)
ck("다른 시트 계산값도 갱신", lambda: c(E, True)["둘째 시트"]["B3"].value == c(E, True)["예산"]["E5"].value * 2)
ck("한글 입력", lambda: c(E)["예산"]["A8"].value == "한글 입력")
ck("마우스로 지은 수식", lambda: str(c(E)["예산"]["B8"].value).startswith("=SUM(") and ":" in str(c(E)["예산"]["B8"].value))
ck("붙인 수식의 참조 이동", lambda: c(E)["예산"]["E10"].value == "=SUM(B10:D10)")
ck("굵게", lambda: c(E)["예산"]["B2"].font.b)
ck("차트 보존", lambda: len(c(E)["예산"]._charts) == 1)
ck("원본은 그대로", lambda: c(f"{o}/files/1-sample.xlsx")["예산"]["B2"].value == 1200)
ck("WebDAV 덮어쓰기", lambda: c(f"{o}/dav/문서/원격 시험.xlsx")["예산"]["A12"].value == "dav-ok" and os.path.exists(f"{o}/dav/문서/원격 시험.xlsx.bak"))
ck("FTP 덮어쓰기", lambda: c(f"{o}/ftp/문서/원격 시험.xlsx")["예산"]["A12"].value == "ftp-ok" and os.path.exists(f"{o}/ftp/문서/원격 시험.xlsx.bak"))
ck("새 문서와 합계", lambda: [x.value for x in c(f"{o}/files/새로 만든 문서.xlsx").active["A"]][:4] == ["hello new", 12, 30, "=SUM(A2:A3)"])
M = f"{o}/files/3-memo (편집).xlsx"
ck("메모와 답글", lambda: "의견\n둘째 줄" in c(M)["예산"]["E5"].comment.text and "답글" in c(M)["예산"]["E5"].comment.text and "옛 노트" in c(M)["예산"]["A3"].comment.text)
ck("답글 연결·해결 표시", lambda: (lambda x: x.count("parentId") == 1 and x.count('done="1"') == 1)(zipfile.ZipFile(M).read("xl/threadedComments/threadedComment1.xml").decode()))
ck("목록에서 친 글자가 본문에 없음", lambda: c(M)["예산"]["E5"].value == "=SUM(E2:E4)")
import glob
ck("포커스 옮기기 실패 없음", lambda: not [l for f in glob.glob(f"{o}/*.log") for l in open(f, encoding="utf-8", errors="replace") if "focus not settled" in l])
O = f"{o}/files/4-ops (편집).xlsx"
P = lambda: c(O)["판매"]
ck("큰 순서로 정렬 + 행 넣기", lambda: [P()[f"C{i}"].value for i in range(2, 9)] == [200, None, 50, 50, 31, 12, 7])
ck("행 넣은 뒤 수식", lambda: P()["C9"].value == "=SUM(C2:C8)" and P()["E4"].value == "=C4*D4" and c(O)["참조"]["A1"].value == "=판매!E9")
ck("바꾸기", lambda: [P()[f"B{i}"].value for i in (4, 5)] == ["울산", "울산"])
ck("취소선·글꼴", lambda: P()["A1"].font.strike and P()["A1"].font.name == "바탕")
ck("칸 합치기", lambda: "A11:C11" in [str(x) for x in P().merged_cells.ranges])
ck("조건부 서식 막대", lambda: any(r.type == "dataBar" for x in P().conditional_formatting for r in x.rules))
ck("글 나누기", lambda: [P()[f"{x}1"].value for x in "GHI"] == ["가", "나", "다"])
ck("차트 만들고 제목", lambda: len(P()._charts) == 1 and "판매 차트" in zipfile.ZipFile(O).read("xl/charts/chart1.xml").decode())
ck("그림 넣기", lambda: len(P()._images) == 1)
ck("틀 고정·바닥글", lambda: P().freeze_panes == "B2" and "&P" in zipfile.ZipFile(O).read("xl/worksheets/sheet1.xml").decode().replace("&amp;", "&"))
ck("새 시트", lambda: c(O).sheetnames[1] == "새로 만든" and c(O)["새로 만든"]["A1"].value == 5 and c(O)["새로 만든"]["A2"].value == "=SUM(A1:A1)")
ck("PDF 내보내기", lambda: open(f"{o}/files/4-ops.pdf", "rb").read(5) == b"%PDF-")
ck("CSV 를 xlsx 로", lambda: [x.value for x in c(glob.glob(f"{o}/files/5-list*.xlsx")[0]).active[2]] == [1, "홍, 길동", 1200])
