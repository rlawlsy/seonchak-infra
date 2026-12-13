"""docs/REPORT.src.md(틀)에 절별 원고를 끼워 docs/REPORT.md를 만든다.
사용: python -I scripts/build_report.py"""
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent
T = ROOT / "tmp"


def read(p):
    return pathlib.Path(p).read_text(encoding="utf-8")


def shift(md, add, strip_title=True):
    """마크다운 제목 수준을 add만큼 내리고, 첫 # 제목은 지운다."""
    out = []
    for line in md.splitlines():
        m = re.match(r"^(#+) (.*)", line)
        if m:
            if strip_title and len(m.group(1)) == 1:
                continue
            line = "#" * min(6, len(m.group(1)) + add) + " " + m.group(2)
        out.append(line)
    return "\n".join(out).strip() + "\n"


src = read(ROOT / "docs" / "REPORT.src.md")
s1 = shift(read(ROOT / "scenarios/s1-failover/README.md"), 1).replace("../../evidence/", "../evidence/")
s4 = shift(read(ROOT / "scenarios/s4-secret-leak/README.md"), 1).replace("../../evidence/", "../evidence/")
ai = shift(read(ROOT / "ai-log.md"), 1)
parts = {
    "⟦STATIC⟧": read(T / "static.md"),
    "⟦LOAD⟧": read(T / "load.md"),
    "⟦AVAIL⟧": read(T / "avail.md"),
    "⟦COST⟧": read(T / "cost.md"),
    "⟦SCEN⟧": read(T / "scen-intro.md") + "\n### 8.1 S1 장애: 앱 서버 한 대 멈춤\n" + s1
    + "\n### 8.2 S4 보안 사고: 시크릿 유출과 비정상 외부 통신\n" + s4,
    "⟦AI⟧": "원본은 저장소 루트의 `ai-log.md`이며 아래에 그대로 옮긴다.\n\n" + ai,
    "⟦RETRO⟧": read(T / "retro.md"),
    "⟦REPRO⟧": read(T / "repro.md") if (T / "repro.md").exists() else "⟦REPRO⟧",
}
for k, v in parts.items():
    src = src.replace(k, v.strip())
extra = {
    "⟦GITLEAKS⟧": read(T / "gitleaks.txt").strip() if (T / "gitleaks.txt").exists() else "⟦GITLEAKS⟧",
    "⟦CI⟧": read(T / "ci.md").strip() if (T / "ci.md").exists() else "",
}
for k, v in extra.items():
    src = src.replace(k, v)
left = sorted(set(re.findall(r"⟦[A-Z]+⟧", src)))
(ROOT / "docs" / "REPORT.md").write_text(src, encoding="utf-8", newline="\n")
print("남은 자리표시:", left or "없음", "| 글자 수:", len(src))
