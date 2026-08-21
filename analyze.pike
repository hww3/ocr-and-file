#!/usr/bin/env pike
//! Document analysis tool: reads OCR text and asks a language model to
//! identify the filing date, sender, and document classification.
//!
//! Usage (pipe from ocr.pike):
//!   pike -M. ocr.pike document.pdf | pike -M. analyze.pike [config.json]
//!
//! Usage (from a saved OCR text file):
//!   pike -M. analyze.pike ocr_output.txt [config.json]
//!
//! If the config path is omitted, it is resolved via $OCR_FILER_CONFIG or
//! defaults to "./config.json" (see Config.pmod). Copy config.example.json
//! to get started. Note only api.base_url, api.token, models.analysis, and
//! analysis.max_tokens are used by this tool.
//!
//! Output: a single JSON object on stdout, e.g.
//! @code
//!   {
//!     "filing_date": { "month": 9, "year": 2024 },
//!     "sender":      "Chase Bank",
//!     "classification": "credit card statement"
//!   }
//! @endcode
//!
//! Errors and progress go to stderr.

// ---------------------------------------------------------------------------
// Configuration — loaded at startup from config.json; see Config.pmod.
// ---------------------------------------------------------------------------

protected string API_BASE_URL;
protected string API_TOKEN;
protected string MODEL_NAME;

//! Characters to send on the first attempt. If confidence is not "high",
//! the full document is sent for a second attempt.
protected constant INITIAL_CHUNK = 8000;

//! Max tokens for the analysis response. The JSON output is small.
protected int MAX_TOKENS;

protected constant SYSTEM_PROMPT =
  "You are a talented financial accounts payable analyst. "
  "Review the document text provided and return a JSON object with exactly "
  "these four fields:\n"
  "  filing_date    - object with integer fields \"month\" and \"year\", "
  "representing when the document should be filed. Prefer billing or invoice "
  "dates when multiple conflicting dates are present.\n"
  "  sender         - string, the name of the entity that sent the document.\n"
  "  classification - string, a short label such as \"credit card statement\", "
  "\"utility bill\", \"loan statement\", \"purchase invoice\", "
  "\"tax document\", \"investment statement\", etc. Choose the best fit; "
  "this list is non-exhaustive.\n"
  "  confidence     - string, your confidence in the above fields given the "
  "text you were shown: \"high\" if all fields are clearly identifiable, "
  "\"medium\" if most are clear but one is uncertain, \"low\" if the text "
  "was insufficient to identify one or more fields reliably.\n"
  "Return only the JSON object. No explanation, no markdown fences.";

// ---------------------------------------------------------------------------
// HTML cleanup
// ---------------------------------------------------------------------------

//! Reduce chandra's HTML output to a compact, readable form before sending
//! to the analysis model.
//!
//! Transformations applied:
//! - @tt{data-bbox} attributes stripped (pixel coordinates, not useful)
//! - @tt{<div data-label="X">} unwrapped to a @tt{[X]} line prefix
//! - @tt{<p>} and @tt{</p>} replaced with newlines
//! - @tt{<br/>} replaced with newlines
//! - @tt{<img>} tags stripped entirely
//! - @tt{<div>} / @tt{</div>} remnants removed
//! - Table markup (@tt{<table>}, @tt{<tr>}, @tt{<td>}, @tt{<th>}, etc.)
//!   and inline emphasis (@tt{<b>}, @tt{<sup>}, etc.) preserved as-is —
//!   they carry useful structural/semantic information for the model.
//! - Runs of blank lines collapsed to a single blank line.
//!
//! Typical savings: ~18% fewer characters vs. raw chandra output.
string clean_ocr_html(string html) {
  // 1. Strip data-bbox="..." attributes.
  html = Regexp.SimpleRegexp(" data-bbox=\"[^\"]*\"")->replace(html, "");

  // 2. Unwrap <div data-label="X"> → newline + [X] prefix.
  //    We do this character-by-character to handle multiline content cleanly.
  string result = "";
  int i = 0;
  int len = sizeof(html);

  while (i < len) {
    // Look for a '<'
    if (html[i] != '<') {
      result += html[i..i];
      i++;
      continue;
    }

    // Find the end of this tag.
    int tag_end = search(html, ">", i);
    if (tag_end < 0) {
      // Malformed — copy remainder verbatim.
      result += html[i..];
      break;
    }

    string tag = html[i..tag_end];  // includes < and >
    string inner = tag[1..<1];      // content between < and >

    if (has_prefix(inner, "div data-label=\"")) {
      // Extract the label value.
      int q1 = search(inner, "\"");
      int q2 = search(inner, "\"", q1 + 1);
      string label = (q1 >= 0 && q2 > q1) ? inner[q1+1..q2-1] : "Block";
      result += "\n[" + label + "] ";
    } else if (inner == "/div") {
      result += "\n";
    } else if (inner == "p" || has_prefix(inner, "p ")) {
      // opening <p> — nothing needed, label prefix serves as separator
    } else if (inner == "/p") {
      result += "\n";
    } else if (inner == "br" || inner == "br/" || inner == "br /") {
      result += "\n";
    } else if (has_prefix(inner, "img ") || inner == "img") {
      // Drop images entirely.
    } else {
      // Keep all other tags (table, tr, td, th, b, sup, h1-h6, etc.) as-is.
      result += tag;
    }

    i = tag_end + 1;
  }

  // 3. Collapse runs of 3+ newlines to 2.
  while (search(result, "\n\n\n") >= 0)
    result = replace(result, "\n\n\n", "\n\n");

  return String.trim_all_whites(result);
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, array(string) argv) {
  // argv[1], if present and not a config file, is treated as the OCR text
  // path; argv[2] (or argv[1] when argv[1] is the config) is the config
  // path override. A bare ".json" argument in slot 1 is treated as config
  // so `analyze.pike config.json` (no text file, reading from stdin) works.
  string text_path, config_arg;
  if (argc >= 2) {
    if (has_suffix(lower_case(argv[1]), ".json")) {
      config_arg = argv[1];
    } else {
      text_path = argv[1];
      if (argc >= 3) config_arg = argv[2];
    }
  }

  string config_path = Config.resolve_path(config_arg);
  mapping cfg;
  mixed cfg_err = catch { cfg = Config.load(config_path); };
  if (cfg_err) {
    werror("%s", stringp(cfg_err) ? cfg_err : Error.mkerror(cfg_err)->message());
    return 1;
  }

  API_BASE_URL = cfg->api->base_url;
  API_TOKEN    = cfg->api->token || "";
  MODEL_NAME   = cfg->models->analysis;
  MAX_TOKENS   = (int)cfg->analysis->max_tokens;

  // Read OCR text from a file argument or from stdin.
  string ocr_text;

  if (text_path) {
    if (!file_stat(text_path)) {
      werror("Error: file not found: %s\n", text_path);
      return 1;
    }
    ocr_text = Stdio.read_file(text_path);
    if (!ocr_text) {
      werror("Error: could not read %s\n", text_path);
      return 1;
    }
  } else {
    // Read from stdin.
    ocr_text = Stdio.stdin->read();
  }

  ocr_text = String.trim_all_whites(ocr_text);
  if (!sizeof(ocr_text)) {
    werror("Error: no input text received.\n");
    return 1;
  }

  int raw_len = sizeof(ocr_text);
  ocr_text = clean_ocr_html(ocr_text);
  werror("Cleaned OCR text: %d → %d chars (-%d%%).\n",
         raw_len, sizeof(ocr_text),
         100 - (sizeof(ocr_text) * 100 / raw_len));

  object ai = OpenAI.Client("", API_BASE_URL);

  // ------------------------------------------------------------------
  // Pass 1: send first INITIAL_CHUNK chars only.
  // ------------------------------------------------------------------
  int total_chars  = sizeof(ocr_text);
  int is_truncated = total_chars > INITIAL_CHUNK;
  string chunk     = is_truncated ? ocr_text[..INITIAL_CHUNK-1] : ocr_text;

  if (is_truncated)
    werror("Pass 1: sending first %d of %d chars to %s ...\n",
           sizeof(chunk), total_chars, MODEL_NAME);
  else
    werror("Analyzing %d chars with %s ...\n", total_chars, MODEL_NAME);

  mapping parsed = call_model(ai, chunk);
  if (!parsed) return 2;

  // ------------------------------------------------------------------
  // Pass 2: if truncated and confidence is not "high", retry in full.
  // ------------------------------------------------------------------
  if (is_truncated && parsed->confidence != "high") {
    werror("Pass 1 confidence: %O — retrying with full document (%d chars) ...\n",
           parsed->confidence || "unknown", total_chars);

    mapping parsed2 = call_model(ai, ocr_text);
    if (!parsed2) return 2;
    parsed = parsed2;
  } else if (is_truncated) {
    werror("Pass 1 confidence: high — skipping full document.\n");
  }

  write("%s\n", Standards.JSON.encode(parsed, Standards.JSON.HUMAN_READABLE));
  return 0;
}

// ---------------------------------------------------------------------------
// Model call helper
// ---------------------------------------------------------------------------

//! Send @[text] to the analysis model and return the parsed JSON mapping,
//! or 0 on failure (error already written to stderr).
mapping|int(0..0) call_model(object ai, string text) {
  OpenAI.ChatCompletion result;
  mixed err = catch {
    result = ai->chat->complete()
      ->model(MODEL_NAME)
      ->max_tokens(MAX_TOKENS)
      ->response_format("json_object")
      ->system(SYSTEM_PROMPT)
      ->user(text)
      ->send();
  };

  if (err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
    return 0;
  }

  string content = result->first_content();

  mixed parsed;
  mixed json_err = catch {
    parsed = Standards.JSON.decode(content);
  };

  if (json_err || !mappingp(parsed)) {
    werror("Warning: model did not return valid JSON. Raw response:\n%s\n",
           content);
    return 0;
  }

  return parsed;
}
