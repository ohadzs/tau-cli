"""Grades from TAU's student portal (my.tau.ac.il) -> portal-grades.json, for ohad-mcp.

    python3 portal.py grades [out.json]      (no file: print it)

Two screens: ExamsAndTasks = every exam per moed (midterm, final) with its own grade and scan status;
CourseGrades = the final course grade. Run hourly by moodle-sync.sh. A failed login writes
~/.config/tau/portal-login-blocked and stops every later run until it is removed (lockout risk).
"""
import json
import pathlib
import sys
import time

import browser_login
from moodle import LOGIN_BLOCK, _tau

BLOCK = pathlib.Path("~/.config/tau/portal-login-blocked").expanduser()
EXAMS = "StudentMainFlow/ExamsAndTasks/DataActionGetExamsAndTasks"
COURSES = "StudentMainFlow/CourseGrades/DataActionGetCourseGradesList"


def _date(v):
    """'2027-02-07' / '20270207' / ISO timestamp -> 'YYYY-MM-DD'; '' for the portal's empty dates."""
    v = (v or "")[:10]
    if len(v) == 8 and v.isdigit():
        v = f"{v[:4]}-{v[4:6]}-{v[6:]}"
    return "" if v.startswith(("1900", "0000")) else v


def _code(v):
    return f"{v[:4]}-{v[4:]}" if len(v) == 8 else v


def exams(rows):
    out = []
    for r in rows:
        if r.get("Exam") != "1":
            continue
        t = r.get("FromTime") or ""
        out.append({"code": _code(r["Course"]), "course": r["CourseDescription"], "semester": r["SemesterGroup"],
                    "exam": r["AssignmentDescription"], "moed": r["DueDescription"], "date": _date(r["DueDate"]),
                    "time": f"{t[:2]}:{t[2:4]}" if len(t) >= 4 else "",
                    "grade": (r.get("FinalGrade") or "").strip() or None,
                    "note": r.get("GradeDescription") or r.get("GradeNote") or "",
                    "grade_updated": _date(r.get("DateGradeUpdate")),
                    "scan_date": _date(r.get("DateScan")), "scan_file": r.get("ScanFileName") or "",
                    "scan_status": r.get("ScanStatus") or "", "appeal_status": r.get("AppealStatus") or ""})
    return out


def finals(rows):
    out = []
    for r in rows:
        updated, grade = _date(r.get("UpdateDate")), (r.get("FinalGrade") or "").strip()
        # the portal shows "0" for a course that has no grade yet; a real 0 comes with a date
        graded = bool(grade) and (grade.strip("0.") != "" or bool(updated))
        out.append({"code": _code(r["CourseNumber"]), "course": r["CourseDescription"],
                    "semester": r["YearAndSemester"], "weight": r["Weight"],
                    "grade": grade if graded else None, "grade_updated": updated,
                    "note": r.get("GradeDescription") or r.get("GradeNote") or r.get("GradeComment") or ""})
    return out


def grades():
    if BLOCK.exists() or LOGIN_BLOCK.exists():
        sys.exit(f"last login failed — fix the password, then rm {BLOCK} / {LOGIN_BLOCK}")
    user, idn, pw = _tau().browser_credentials()
    try:
        data = browser_login.screens(user, idn, pw, {"ExamsAndTasks": EXAMS, "CourseGrades": COURSES})
    except browser_login.WrongCredentials as e:
        BLOCK.touch()
        sys.exit(f"portal login failed, blocked until {BLOCK} is removed: {e}")
    return {"at": int(time.time()), "exams": exams(data[EXAMS]["ExamsAndTasksLis"]["List"]),
            "courses": finals(data[COURSES]["CourseGradesList"]["List"])}


def main():
    if len(sys.argv) < 2 or sys.argv[1] != "grades":
        sys.exit(__doc__)
    text = json.dumps(grades(), ensure_ascii=False, indent=1)
    if len(sys.argv) > 2:
        out = pathlib.Path(sys.argv[2])
        tmp = out.with_suffix(".tmp")
        tmp.write_text(text, encoding="utf-8")
        tmp.replace(out)
    else:
        print(text)


if __name__ == "__main__":
    main()
