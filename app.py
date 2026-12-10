"""Small, server-rendered search demo for the existing ECK index."""

import html
import http.client
import json
import logging
import os
import re
import ssl
import unicodedata
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from string import Template
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, quote, urlsplit
from urllib.request import HTTPSHandler, HTTPRedirectHandler, ProxyHandler, Request, build_opener

ROOT = Path(__file__).resolve().parent
PAGE = Template((ROOT / "index.html").read_text(encoding="utf-8"))
STYLESHEET = (ROOT / "style.css").read_bytes()
INDEX = "mittelerde-figuren"
RESULT_LIMIT = 25
SOUNDEX_DIGITS = {
    letter: str(digit)
    for digit, letters in enumerate(("", "BFPV", "CGJKQSXZ", "DT", "L", "MN", "R"))
    for letter in letters
}
EXAMPLES = (
    ("Gandalf", "Gandalf vor Frodo", "Der exakte Name wiegt stärker als eine Erwähnung im Beschreibungstext."),
    ("Poromir", "Boromir", "Die Fuzzy-Suche toleriert den vertauschten Anfangsbuchstaben."),
    ("Gandolph", "Gandalf", "Beide Namen ergeben den Soundex-Code G534."),
    ("Hobbit", "Frodo, Sam und Gollum", "Die Suche findet den gespeicherten Wert im Feld Rasse."),
    ("Gondor Schildkampf", "Boromir", "Gondor steht in der Herkunft, Schildkampf in den Fähigkeiten."),
)
MATCH_LABELS = {
    "exakt": "Exakter Name",
    "rasse": "Rasse",
    "mehrere_felder": "Volltext",
    "fuzzy": "Fuzzy",
    "phonetisch": "Phonetisch",
}


def soundex_codes(text):
    """Match the Soundex normalization used to index the ten lab documents."""
    normalized = unicodedata.normalize("NFKD", text)
    normalized = "".join(letter for letter in normalized if unicodedata.category(letter)[0] != "M")
    codes = []
    for word in re.findall("[A-Z]+", normalized.upper()):
        code = word[0]
        previous = SOUNDEX_DIGITS.get(word[0])
        for letter in word[1:]:
            if letter in "HW":
                continue
            digit = SOUNDEX_DIGITS.get(letter)
            if digit and digit != previous:
                code += digit
            previous = digit
            if len(code) == 4:
                break
        codes.append(code.ljust(4, "0"))
    return list(dict.fromkeys(codes))


def search_query(text):
    clauses = [
        {"constant_score": {
            "filter": {"match": {"name.exact": text}}, "boost": 25, "_name": "exakt",
        }},
        {"constant_score": {
            "filter": {"term": {"rasse": {"value": text, "case_insensitive": True}}},
            "boost": 12, "_name": "rasse",
        }},
        {"combined_fields": {
            "query": text, "fields": ["name^5", "herkunft^2", "faehigkeiten^2", "beschreibung"],
            "operator": "and", "_name": "mehrere_felder",
        }},
        {"multi_match": {
            "query": text, "fields": ["name^4", "herkunft^2", "faehigkeiten^2", "beschreibung"],
            "type": "best_fields", "operator": "and", "fuzziness": "AUTO",
            "boost": 0.6, "_name": "fuzzy",
        }},
    ]
    codes = soundex_codes(text)
    if codes:
        clauses.append({"constant_score": {
            "filter": {"terms": {"name_phonetic": codes}}, "boost": 0.3, "_name": "phonetisch",
        }})
    return {
        "size": RESULT_LIMIT,
        "track_total_hits": True,
        "_source": ["name", "herkunft", "alter", "alter_status", "rasse",
                    "faehigkeiten", "beschreibung", "quelle"],
        "query": {"bool": {"should": clauses, "minimum_should_match": 1}},
    }


class RejectRedirects(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Elasticsearch:
    def __init__(self):
        url = os.environ["ELASTIC_URL"].rstrip("/")
        parsed = urlsplit(url)
        if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.query or parsed.fragment:
            raise ValueError("ELASTIC_URL muss eine HTTPS-Adresse ohne Zugangsdaten sein.")
        key = Path(os.environ["ELASTIC_API_KEY_FILE"]).read_text(encoding="utf-8").strip()
        if not key:
            raise ValueError("Die Datei für den Elasticsearch-API-Key ist leer.")
        self.url = f"{url}/{INDEX}/_search"
        self.key = key
        self.opener = build_opener(
            ProxyHandler({}), RejectRedirects(),
            HTTPSHandler(context=ssl.create_default_context(cafile=os.environ["ELASTIC_CA_FILE"])),
        )

    def search(self, text):
        request = Request(self.url, data=json.dumps(search_query(text)).encode(), headers={
            "Content-Type": "application/json",
            "Authorization": f"ApiKey {self.key}",
        })
        with self.opener.open(request, timeout=5) as response:
            result = json.load(response)
        if result.get("timed_out") or result.get("_shards", {}).get("failed"):
            raise ValueError("Elasticsearch lieferte nur Teilergebnisse.")
        return result["hits"]


def escape(value):
    return html.escape(str(value))


def render_examples():
    rows = []
    for term, result, why in EXAMPLES:
        rows.append(
            f'<tr><th scope="row"><a href="/?q={quote(term)}">{escape(term)}</a></th>'
            f'<td>{escape(result)}</td><td>{escape(why)}</td></tr>'
        )
    return "".join(rows)


def render_card(hit, rank):
    source = hit["_source"]
    age = source.get("alter")
    age_label = source.get("alter_status") or "unbekannt"
    if age is not None:
        age_label = f"ca. {age} Jahre" if age_label.startswith("ca.") else f"{age} Jahre"
    skills = "".join(f"<li>{escape(skill)}</li>" for skill in source.get("faehigkeiten", []))
    labels = "".join(
        f"<li>{label}</li>" for key, label in MATCH_LABELS.items() if key in hit.get("matched_queries", [])
    )
    score = f'{hit["_score"]:.2f}'.replace(".", ",")
    return f"""
    <article class="result">
      <div class="result-head">
        <span class="rank">{rank:02}</span>
        <div><h3>{escape(source["name"])}</h3>
        <p class="meta">{escape(source["rasse"])} · {escape(source["herkunft"])} · {escape(age_label)}</p></div>
        <p class="score"><span>Score</span> {score}</p>
      </div>
      <p class="description">{escape(source["beschreibung"])}</p>
      <ul class="skills" aria-label="Fähigkeiten">{skills}</ul>
      <ul class="matches" aria-label="Passende Suchklauseln">{labels}</ul>
    </article>"""


def render_results(hits):
    total = hits["total"]["value"]
    if not total:
        return '<h2>0 Treffer</h2><p class="empty">Keine passende Figur gefunden. Probiere einen Namen oder eines der Suchbeispiele.</p>'
    heading = "1 Treffer" if total == 1 else f"{total} Treffer"
    if total > RESULT_LIMIT:
        heading += f" · die besten {RESULT_LIMIT}"
    return f"<h2>{heading}</h2>" + "".join(
        render_card(hit, rank) for rank, hit in enumerate(hits["hits"], start=1)
    )


class Handler(BaseHTTPRequestHandler):
    def send_content(self, status, content_type, body):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/healthz":
            self.send_content(200, "text/plain", b"ok\n")
            return
        if target.path == "/style.css":
            self.send_content(200, "text/css; charset=utf-8", STYLESHEET)
            return
        if target.path != "/":
            self.send_error(404)
            return

        text = parse_qs(target.query).get("q", [""])[0].strip()
        status = 200
        results = ""
        if len(text) > 120:
            status = 400
            results = '<p class="empty" role="alert">Bitte verwende höchstens 120 Zeichen.</p>'
        elif text:
            try:
                results = render_results(self.server.elastic.search(text))
            except HTTPError as error:
                status = 502
                logging.warning("Elasticsearch antwortete mit HTTP %s", error.code)
                message = {
                    401: "Der API-Key ist ungültig oder abgelaufen.",
                    403: "Der API-Key hat keinen Lesezugriff auf den Suchindex.",
                    404: "Der Index mittelerde-figuren wurde nicht gefunden.",
                }.get(error.code, "Elasticsearch konnte die Abfrage nicht ausführen.")
                results = f'<p class="empty" role="alert">{message}</p>'
            except (URLError, OSError, http.client.HTTPException, ValueError, KeyError) as error:
                status = 502
                logging.warning("Elasticsearch-Suche fehlgeschlagen: %s", type(error).__name__)
                results = '<p class="empty" role="alert">Elasticsearch ist gerade nicht erreichbar oder lieferte keine vollständige Antwort.</p>'

        page = PAGE.substitute(query=escape(text[:120]), results=results, examples=render_examples())
        self.send_content(status, "text/html; charset=utf-8", page.encode())


def main():
    logging.basicConfig(level=logging.INFO)
    elastic = Elasticsearch()
    port = int(os.environ.get("PORT", "8080"))
    with ThreadingHTTPServer(("0.0.0.0", port), Handler) as server:
        server.elastic = elastic
        logging.info("Suchdemo bereit auf Port %s", port)
        server.serve_forever()


if __name__ == "__main__":
    main()
