#!/usr/bin/env python3
"""USB Wi-Fi print server.

Open the page from any device on the LAN, pick a file, and it is printed on the
USB printer attached to this machine. Printing itself is done by CUPS (`lp`);
this app is only the upload form and a status view.
"""
import os
import re
import shutil
import subprocess
import tempfile
import threading
import time
from collections import deque

from flask import Flask, jsonify, request, send_from_directory
from werkzeug.utils import secure_filename

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("PORT", "8080"))
PRINTER_NAME = os.environ.get("PRINTER_NAME", "USB_Printer")
MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "100"))

# Formats CUPS can print on its own (pdf, postscript, plain text, common images).
DIRECT_TYPES = {"pdf", "ps", "txt", "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"}
# Formats converted to PDF with LibreOffice first (only if it is installed).
OFFICE_TYPES = {"doc", "docx", "odt", "rtf", "xls", "xlsx", "ods", "ppt", "pptx", "odp"}
SOFFICE = shutil.which("soffice") or shutil.which("libreoffice")
ALLOWED_TYPES = DIRECT_TYPES | (OFFICE_TYPES if SOFFICE else set())

PAGES_RE = re.compile(r"^\d+(-\d+)?(,\d+(-\d+)?)*$")
SIDES = {
    "one": "one-sided",
    "long": "two-sided-long-edge",
    "short": "two-sided-short-edge",
}

# Plain-English versions of the CUPS printer-state-reasons worth telling people about.
ALERTS = {
    "offline": "Printer is offline or switched off",
    "media-empty": "Out of paper",
    "media-needed": "Out of paper",
    "media-jam": "Paper jam",
    "toner-empty": "Out of toner",
    "marker-supply-empty": "Out of ink/toner",
    "cover-open": "Cover is open",
    "door-open": "Door is open",
}

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = (MAX_UPLOAD_MB + 1) * 1024 * 1024

recent_jobs = deque(maxlen=15)  # newest first: {id, name, copies, time}
office_lock = threading.Lock()  # LibreOffice does not like concurrent runs


def run(cmd, timeout=30, **kwargs):
    env = {**os.environ, "LC_ALL": "C"}  # CUPS tools print English only with LC_ALL=C
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env, **kwargs)


def get_printers():
    """Return {name: {state, detail}} for every CUPS queue, or {} if CUPS is unavailable."""
    try:
        out = run(["lpstat", "-l", "-p"]).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    printers, current, expect_reason = {}, None, False
    for line in out.splitlines():
        m = re.match(r"printer (\S+) (.*)", line)
        if m:
            name, rest = m.groups()
            state = "printing" if rest.startswith("now printing") else \
                    "idle" if rest.startswith("is idle") else "stopped"
            current = printers[name] = {"state": state, "detail": ""}
            expect_reason = True
        elif current is None:
            continue
        elif expect_reason:
            expect_reason = False  # CUPS puts the printer's last message right after the header line
            message = line.strip()
            if line.startswith("\t") and message != "Form mounted:":
                current["detail"] = message if current["state"] == "stopped" else "Last message: " + message
        elif line.strip().startswith("Alerts:") and not current["detail"]:
            reasons = [r.strip() for r in line.split(":", 1)[1].split(",")]
            current["detail"] = describe_alerts(reasons)
    return printers


def describe_alerts(reasons):
    messages = []
    for reason in reasons:
        key = re.sub(r"-(report|warning|error)$", "", reason)
        if key in ("none", ""):
            continue
        text = ALERTS.get(key, key.replace("-", " ").capitalize())
        if text not in messages:
            messages.append(text)
    return ", ".join(messages)


def pick_printer(printers):
    if not printers:
        return None
    if PRINTER_NAME in printers:
        return PRINTER_NAME
    try:
        out = run(["lpstat", "-d"]).stdout
    except (OSError, subprocess.SubprocessError):
        out = ""
    m = re.search(r"destination: (\S+)", out)
    if m and m.group(1) in printers:
        return m.group(1)
    return next(iter(printers))


def active_job_ids(printer):
    try:
        out = run(["lpstat", "-W", "not-completed", "-o", printer]).stdout
    except (OSError, subprocess.SubprocessError):
        return set()
    return {int(m.group(1)) for m in re.finditer(r"^\S+-(\d+)\s", out, re.M)}


def to_pdf(src, outdir):
    """Convert an office document to PDF with LibreOffice; returns the PDF path."""
    env = {**os.environ, "HOME": os.environ.get("HOME") or tempfile.gettempdir()}
    with office_lock:
        r = subprocess.run(
            [SOFFICE, "--headless", "--norestore", "--convert-to", "pdf", "--outdir", outdir, src],
            capture_output=True, text=True, timeout=180, env=env,
        )
    pdf = os.path.join(outdir, os.path.splitext(os.path.basename(src))[0] + ".pdf")
    if not os.path.exists(pdf):
        raise RuntimeError("Could not convert this document to PDF: " + (r.stderr or r.stdout).strip()[:200])
    return pdf


def submit(printer, path, title, copies, pages, sides):
    cmd = ["lp", "-d", printer, "-n", str(copies), "-t", title]
    if pages:
        cmd += ["-P", pages]
    if sides:
        cmd += ["-o", "sides=" + sides]
    r = run(cmd + [path])
    m = re.search(r"request id is \S+-(\d+)", r.stdout)
    if r.returncode != 0 or not m:
        raise RuntimeError((r.stderr or r.stdout).strip() or "lp failed")
    return int(m.group(1))


@app.route("/")
def index():
    resp = send_from_directory(HERE, "index.html")
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/status")
def api_status():
    printers = get_printers()
    name = pick_printer(printers)
    if name is None:
        printer = {"name": None, "state": "missing",
                   "detail": "No printer set up yet. Plug it in, switch it on and re-run install.sh."}
    else:
        printer = {"name": name, **printers[name]}
    active = active_job_ids(name) if name else set()
    jobs = [{**j, "status": "printing" if j["id"] in active else "sent"} for j in recent_jobs]
    return jsonify(printer=printer, jobs=jobs, types=sorted(ALLOWED_TYPES), office=bool(SOFFICE),
                   max_mb=MAX_UPLOAD_MB)


@app.route("/api/print", methods=["POST"])
def api_print():
    name = pick_printer(get_printers())
    if name is None:
        return jsonify(error="No printer is set up on this machine."), 503

    uploads = [f for f in request.files.getlist("files") if f.filename]
    if not uploads:
        return jsonify(error="Choose a file first."), 400

    try:
        copies = max(1, min(99, int(request.form.get("copies", "1"))))
    except ValueError:
        return jsonify(error="Copies must be a number."), 400
    pages = request.form.get("pages", "").replace(" ", "")
    if pages and not PAGES_RE.match(pages):
        return jsonify(error="Pages must look like 1-3,5."), 400
    sides = SIDES.get(request.form.get("sides", "one"))

    results = []
    for upload in uploads:
        original = os.path.basename(upload.filename)
        ext = os.path.splitext(original)[1].lower().lstrip(".")
        if ext not in ALLOWED_TYPES:
            hint = " (install LibreOffice with `sudo ./install.sh --office` for Word/Excel/PowerPoint)" \
                if ext in OFFICE_TYPES else ""
            results.append({"name": original, "ok": False, "error": f"Unsupported file type .{ext}{hint}"})
            continue
        with tempfile.TemporaryDirectory(prefix="print-") as tmp:
            path = os.path.join(tmp, "upload." + ext)
            upload.save(path)
            try:
                if ext in OFFICE_TYPES:
                    path = to_pdf(path, tmp)
                job_id = submit(name, path, secure_filename(original) or "upload", copies, pages, sides)
            except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
                results.append({"name": original, "ok": False, "error": str(exc)})
                continue
        recent_jobs.appendleft({"id": job_id, "name": original, "copies": copies,
                                "time": time.strftime("%H:%M:%S")})
        results.append({"name": original, "ok": True, "job": job_id})
    return jsonify(results=results)


@app.route("/api/cancel/<int:job_id>", methods=["POST"])
def api_cancel(job_id):
    name = pick_printer(get_printers())
    if name is None or job_id not in {j["id"] for j in recent_jobs}:
        return jsonify(error="Unknown job."), 404
    r = run(["cancel", f"{name}-{job_id}"])
    if r.returncode != 0:
        return jsonify(error=(r.stderr or "Could not cancel the job.").strip()), 500
    return jsonify(ok=True)


@app.errorhandler(413)
def too_large(_):
    return jsonify(error=f"File is too large (limit {MAX_UPLOAD_MB} MB)."), 413


if __name__ == "__main__":
    from waitress import serve

    print(f"Print server listening on http://0.0.0.0:{PORT}  (printer queue: {PRINTER_NAME})", flush=True)
    serve(app, host="0.0.0.0", port=PORT, threads=8, max_request_body_size=(MAX_UPLOAD_MB + 2) * 1024 * 1024)
