#!/usr/bin/env pike
//! PDF auto-filer: watches a directory for new PDF files and files each one
//! using OCR + document analysis to determine the destination path.
//!
//! Usage:
//!   pike -M. filer.pike [config.json]
//!
//! If the config path is omitted, it is resolved via
//! $OCR_FILER_CONFIG or defaults to "./config.json" (see Config.pmod).
//! Copy config.example.json to get started.
//!
//! Destination path format:
//!   <output_dir>/<year>/<month>/<Sender>-<classification>.pdf
//!   e.g. /output/2024/10/Chase-credit card statement.pdf
//!
//! If a destination file already exists, "-1", "-2", etc. are appended.
//!
//! Within <watch_dir> two subdirectories are created automatically:
//!   processed/  — originals moved here after successful filing
//!   failed/     — originals moved here if OCR or analysis fails
//!
//! Uses Filesystem.Monitor for efficient, event-driven file detection
//! (backed by FSEvents on macOS, inotify on Linux).

// ---------------------------------------------------------------------------
// Configuration — loaded at startup from config.json; see Config.pmod.
// ---------------------------------------------------------------------------

protected string API_BASE_URL;
protected string API_TOKEN;
protected string MAGICK;
protected string OCR_MODEL;
protected string ANALYSIS_MODEL;
protected int    OCR_DPI;
protected int    OCR_MAX_TOKENS;
protected int    ANALYSIS_MAX_TOKENS;

protected string SMTP_SERVER;
protected string REPORT_ADDR;
// Seconds the inbox must be empty before a batch report is sent.
protected int BATCH_IDLE_SECS;

protected constant OCR_PROMPT = "Convert this image to markdown.";

protected constant ANALYSIS_SYSTEM_PROMPT =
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
// Globals
// ---------------------------------------------------------------------------

protected string watch_dir;
protected string output_dir;
protected string processed_dir;
protected string failed_dir;

//! Config file path this run was started with, and the resolved path to
//! its sender_aliases.json. Both set once in main() and read again by the
//! background consolidation_worker() thread, which re-invokes
//! extract_corpus.pike/consolidate_senders.pike with the same config.
protected string config_path;
protected string aliases_path;

//! Sender alias table produced by consolidate_senders.pike, keyed by
//! SenderKey.normalize_key(raw_sender) -> canonical display name. Loaded
//! once at startup; empty mapping if sender_aliases.json doesn't exist yet
//! (a fresh install, or before the corpus tools have ever been run) —
//! that's a normal, non-fatal state, not an error.
protected mapping(string:string) sender_aliases = ([]);

//! Queue of absolute PDF paths waiting to be processed.
//! The worker thread drains this one item at a time so only one
//! OCR/analysis request is ever in flight at once.
protected ADT.Queue work_queue = ADT.Queue();

//! Mutex + condition used to sleep the worker when the queue is empty.
protected Thread.Mutex  queue_mutex = Thread.Mutex();
protected Thread.Condition queue_cond  = Thread.Condition();

//! Basenames currently in the queue or being processed — prevents the same
//! file being enqueued twice (e.g. file_created + stable_data_change race).
protected multiset(string) in_flight = (< >);

// ---------------------------------------------------------------------------
// Batch tracking (protected by a mutex — process_file runs in threads)
// ---------------------------------------------------------------------------

protected Thread.Mutex batch_mutex = Thread.Mutex();

//! Results accumulated for the current batch.
//! Each entry is a mapping with keys: filename, success (int), dest (string|0),
//! sender (string|0), classification (string|0), year (int), month (int).
protected array(mapping) batch_results = ({});

//! call_out id for the idle timer; 0 when no timer is pending.
protected mixed batch_timer_id = 0;

// ---------------------------------------------------------------------------
// Utility
// ---------------------------------------------------------------------------

//! Return the current timestamp as a log prefix.
protected string ts() {
  mapping t = localtime(time());
  return sprintf("[%04d-%02d-%02d %02d:%02d:%02d] ",
                 1900 + t->year, t->mon + 1, t->mday,
                 t->hour, t->min, t->sec);
}

//! Log a message to stderr with timestamp.
protected void log(string fmt, mixed ... args) {
  werror(ts() + sprintf(fmt, @args) + "\n");
}

//! Sanitise a string for use in a filename: replace path separators and
//! control characters with a space, collapse multiple spaces.
protected string sanitise(string s) {
  s = replace(s, ({ "/", "\\", ":", "*", "?", "\"", "<", ">", "|" }),
                 ({ " ",  " ",  " ", " ", " ",  " ",  " ", " ", " " }));
  // Collapse runs of spaces.
  while (search(s, "  ") >= 0)
    s = replace(s, "  ", " ");
  return String.trim_all_whites(s);
}

// ---------------------------------------------------------------------------
// OCR (mirrors ocr.pike logic, inlined for single-process use)
// ---------------------------------------------------------------------------

//! Count PDF pages via "magick identify".
protected int count_pages(string pdf_path) {
  Stdio.File pipe_read  = Stdio.File();
  Stdio.File pipe_write = pipe_read->pipe();
  object proc = Process.create_process(
    ({ MAGICK, "identify", "-format", "%n\n", pdf_path }),
    ([ "stdout": pipe_write ])
  );
  pipe_write->close();
  string out = pipe_read->read();
  pipe_read->close();
  proc->wait();
  array(string) lines = (out / "\n") - ({ "" });
  if (!sizeof(lines)) return 1;
  int n = (int)lines[0];
  return n > 0 ? n : 1;
}

//! Rasterize one PDF page to a JPEG file.
protected int rasterize_page(string pdf_path, int page_index,
                              string out_path) {
  object proc = Process.create_process(
    ({ MAGICK, "-density", (string)OCR_DPI,
       pdf_path + "[" + page_index + "]",
       "-quality", "90", out_path }),
    ([])
  );
  return proc->wait() == 0;
}

//! OCR a single page of a PDF. Returns the text (with page header if
//! total_pages > 1), or 0 on any failure.
protected string|int(0..0) ocr_single_page(string pdf_path, int page_index,
                                            int total_pages, object ai) {
  string tmp_dir = sprintf("/tmp/filer_ocr_%d_%d", getpid(), time());
  mkdir(tmp_dir);

  string img_path = sprintf("%s/page_%04d.jpg", tmp_dir, page_index);
  if (!rasterize_page(pdf_path, page_index, img_path)) {
    log("OCR: rasterize failed for page %d of %s", page_index + 1, pdf_path);
    rm(tmp_dir);
    return 0;
  }

  string img_data = Stdio.read_file(img_path);
  rm(img_path);
  if (!img_data) {
    rm(tmp_dir);
    return 0;
  }

  mixed result;
  mixed err = catch {
    result = ai->chat->complete()
      ->model(OCR_MODEL)
      ->max_tokens(OCR_MAX_TOKENS)
      ->user_parts(({
        OpenAI.image_url_part(img_data, "image/jpeg"),
        OpenAI.text_part(OCR_PROMPT),
      }))
      ->send();
  };

  rm(tmp_dir);

  if (err) {
    log("OCR: API error on page %d: %s",
        page_index + 1, Error.mkerror(err)->message());
    return 0;
  }

  string text = result->first_content();
  return total_pages > 1
    ? sprintf("--- Page %d ---\n%s", page_index + 1, text)
    : text;
}

//! OCR pages 2..N of a PDF (indices 1..total_pages-1).
//! Returns concatenated page texts, or 0 if any page fails.
protected string|int(0..0) ocr_remaining_pages(string pdf_path,
                                                int total_pages, object ai) {
  string tmp_dir = sprintf("/tmp/filer_ocr_%d_%d", getpid(), time());
  mkdir(tmp_dir);

  array(string) page_texts = ({});
  int ok = 1;

  for (int i = 1; i < total_pages; i++) {
    string img_path = sprintf("%s/page_%04d.jpg", tmp_dir, i);
    if (!rasterize_page(pdf_path, i, img_path)) {
      log("OCR: rasterize failed for page %d of %s", i + 1, pdf_path);
      ok = 0;
      break;
    }

    string img_data = Stdio.read_file(img_path);
    rm(img_path);
    if (!img_data) { ok = 0; break; }

    mixed result;
    mixed err = catch {
      result = ai->chat->complete()
        ->model(OCR_MODEL)
        ->max_tokens(OCR_MAX_TOKENS)
        ->user_parts(({
          OpenAI.image_url_part(img_data, "image/jpeg"),
          OpenAI.text_part(OCR_PROMPT),
        }))
        ->send();
     };

    if (err) {
      log("OCR: API error on page %d: %s",
          i + 1, Error.mkerror(err)->message());
      ok = 0;
      break;
    }

    string text = result->first_content();
    page_texts += ({ sprintf("--- Page %d ---\n%s", i + 1, text) });
  }

  rm(tmp_dir);
  return ok ? (page_texts * "\n\n") : 0;
}

// ---------------------------------------------------------------------------
// HTML cleanup (mirrors analyze.pike logic)
// ---------------------------------------------------------------------------

protected string clean_ocr_html(string html) {
  html = Regexp.SimpleRegexp(" data-bbox=\"[^\"]*\"")->replace(html, "");

  string result = "";
  int i = 0;
  int len = sizeof(html);

  while (i < len) {
    if (html[i] != '<') { result += html[i..i]; i++; continue; }
    int tag_end = search(html, ">", i);
    if (tag_end < 0) { result += html[i..]; break; }
    string tag   = html[i..tag_end];
    string inner = tag[1..<1];

    if (has_prefix(inner, "div data-label=\"")) {
      int q1 = search(inner, "\"");
      int q2 = search(inner, "\"", q1 + 1);
      string label = (q1 >= 0 && q2 > q1) ? inner[q1+1..q2-1] : "Block";
      result += "\n[" + label + "] ";
    } else if (inner == "/div") {
      result += "\n";
    } else if (inner == "p" || has_prefix(inner, "p ")) {
      // nothing
    } else if (inner == "/p") {
      result += "\n";
    } else if (inner == "br" || inner == "br/" || inner == "br /") {
      result += "\n";
    } else if (has_prefix(inner, "img ") || inner == "img") {
      // drop
    } else {
      result += tag;
    }
    i = tag_end + 1;
  }

  while (search(result, "\n\n\n") >= 0)
    result = replace(result, "\n\n\n", "\n\n");

  return String.trim_all_whites(result);
}

// ---------------------------------------------------------------------------
// Analysis
// ---------------------------------------------------------------------------

//! Send text to the analysis model, return decoded JSON mapping or 0.
//! Retries up to MAX_ANALYSIS_RETRIES times on transient errors (e.g. the
//! model returning a non-JSON body or a memory-pressure 500).
//! Waits ANALYSIS_BACKOFF_BASE * attempt seconds between attempts so omlx
//! has time to settle memory pressure before we try again.
protected constant MAX_ANALYSIS_RETRIES  = 2;
protected constant ANALYSIS_BACKOFF_BASE = 5;  // seconds

protected mapping|int(0..0) call_analysis_model(object ai, string text) {
  for (int attempt = 1; attempt <= 1 + MAX_ANALYSIS_RETRIES; attempt++) {
    if (attempt > 1) {
      int delay = ANALYSIS_BACKOFF_BASE * (attempt - 1);
      log("Analysis: waiting %ds before retry (attempt %d of %d)...",
          delay, attempt, 1 + MAX_ANALYSIS_RETRIES);
      sleep(delay);
    }

    OpenAI.ChatCompletion result;
    mixed err = catch {
      result = ai->chat->complete()
        ->model(ANALYSIS_MODEL)
        ->max_tokens(ANALYSIS_MAX_TOKENS)
        ->response_format("json_object")
        ->system(ANALYSIS_SYSTEM_PROMPT)
        ->user(text)
        ->send();
    };
    if (err) {
      object e = Error.mkerror(err);
      log("Analysis API error (attempt %d): %s", attempt, e->message());
      // Log the raw response body if the error carried one.
      if (objectp(err) && err->response_body && sizeof(err->response_body))
        log("Analysis raw response:\n%s", err->response_body);
      continue;
    }

    string content = result->first_content();
    mixed parsed;
    mixed json_err = catch { parsed = Standards.JSON.decode(content); };
    if (json_err || !mappingp(parsed)) {
      log("Analysis: model did not return valid JSON (attempt %d):\n%s",
          attempt, content);
      continue;
    }
    return parsed;
  }

  log("Analysis: all %d attempts failed.", 1 + MAX_ANALYSIS_RETRIES);
  return 0;
}

//! Set to 1 whenever canonicalize_sender() misses the alias table during
//! the current batch (i.e. a sender was filed under a raw/unaliased name).
//! Read and cleared by send_batch_report() to decide whether to kick off a
//! background consolidation pass. Protected by batch_mutex, same as the
//! rest of the batch state.
protected int batch_had_alias_miss = 0;

//! Look up a raw sender string in the sender_aliases.json table and return
//! its canonical display name, or the original string unchanged if it has
//! no known alias (a brand-new sender, or the alias table hasn't been
//! generated/updated yet). Read-only, no LLM call — that consolidation
//! step is a separate, offline tool (consolidate_senders.pike).
protected string canonicalize_sender(string raw) {
  if (!raw || !sizeof(raw)) return raw;
  string key = SenderKey.normalize_key(raw);
  string canonical = sender_aliases[key];
  if (canonical && canonical != raw) {
    log("Sender alias: %O -> %O", raw, canonical);
  } else if (!canonical) {
    // Unknown key: either a brand-new sender, or one not yet consolidated.
    // Flag it so the batch-idle hook knows to run extraction+consolidation.
    Thread.MutexKey key2 = batch_mutex->lock();
    batch_had_alias_miss = 1;
    destruct(key2);
  }
  return canonical || raw;
}

//! Run analysis on cleaned OCR text. Returns mapping or 0.
protected mapping|int(0..0) analyse(object ai, string ocr_text) {
  ocr_text = clean_ocr_html(ocr_text);

  log("Analysis: %d chars", sizeof(ocr_text));

  mapping result = call_analysis_model(ai, ocr_text);
  if (!result) return 0;

  if (stringp(result->sender) && sizeof(result->sender))
    result->sender = canonicalize_sender(result->sender);

  log("Analysis result: %d/%02d | %s | %s | confidence=%s",
      (int)(result->filing_date && result->filing_date->year),
      (int)(result->filing_date && result->filing_date->month),
      result->sender || "?",
      result->classification || "?",
      result->confidence || "?");

  return result;
}

// ---------------------------------------------------------------------------
// Filing
// ---------------------------------------------------------------------------

//! Build the destination file path, adding "-n" suffix if the file exists.
protected string destination_path(mapping meta) {
  int    month = (int)meta->filing_date->month;
  int    year  = (int)meta->filing_date->year;
  string sender = sanitise(meta->sender || "Unknown");
  string classification = sanitise(meta->classification || "document");

  string dir = sprintf("%s/%d/%02d", output_dir, year, month);
  string base = sender + "-" + classification;

  // First candidate: base name with no suffix.
  string candidate = dir + "/" + base + ".pdf";
  if (!file_stat(candidate)) return candidate;

  // Increment suffix until we find a free slot.
  for (int n = 1; ; n++) {
    candidate = sprintf("%s/%s-%d.pdf", dir, base, n);
    if (!file_stat(candidate)) return candidate;
  }
}

//! Ensure a directory path exists, creating intermediate dirs as needed.
protected int ensure_dir(string path) {
  array(string) parts = path / "/";
  string current = "";
  foreach (parts, string part) {
    if (!sizeof(part)) { current += "/"; continue; }
    current += part;
    if (!file_stat(current))
      if (!mkdir(current)) return 0;
    current += "/";
  }
  return 1;
}

//! Move src to dst, creating dst's parent directories as needed.
//! Prefer a real filesystem move; fall back to copy+remove if needed
//! (e.g. across filesystems).
//! Returns 1 on success, 0 on failure.
protected int move_file(string src, string dst) {
  string dst_dir = (dst / "/")[..<1] * "/";
  if (!ensure_dir(dst_dir)) {
    log("Could not create directory: %s", dst_dir);
    return 0;
  }

  if (mv(src, dst))
    return 1;

  log("move_file: mv() failed, falling back to copy: %s -> %s", src, dst);

  // Read once; an empty file legitimately returns "" not 0.
  string data = Stdio.read_bytes(src);
  if (!data) {
    log("move_file: cannot read source: %s", src);
    return 0;
  }
  if (!Stdio.write_file(dst, data)) {
    log("move_file: cannot write: %s", dst);
    return 0;
  }
  rm(src);
  return 1;
}

// ---------------------------------------------------------------------------
// Batch reporting
// ---------------------------------------------------------------------------

//! Record the outcome of one file into the current batch, then reset the
//! idle timer — but only if the work queue is also empty (i.e. no more
//! files are waiting to be processed).  Called from the worker thread.
protected void record_result(mapping result) {
  Thread.MutexKey key = batch_mutex->lock();
  batch_results += ({ result });

  // Cancel any existing idle timer.
  if (batch_timer_id) {
    remove_call_out(batch_timer_id);
    batch_timer_id = 0;
  }
  // Only arm the report timer when nothing else is queued or in flight.
  // in_flight still contains the current file's basename at this point
  // (cleared by the worker after record_result returns), so subtract 1.
  int pending = sizeof(work_queue) + sizeof(in_flight) - 1;
  if (pending <= 0)
    batch_timer_id = call_out(send_batch_report, BATCH_IDLE_SECS);
  destruct(key);
}

//! Build and send the batch report email, then clear batch state.
//! Runs on the main event loop (called via call_out).
protected void send_batch_report() {
  Thread.MutexKey key = batch_mutex->lock();
  array(mapping) results = batch_results;
  int had_alias_miss = batch_had_alias_miss;
  batch_results = ({});
  batch_had_alias_miss = 0;
  batch_timer_id = 0;
  destruct(key);

  if (!sizeof(results)) return;

  // If this batch filed anything under a raw/unaliased sender name, kick
  // off a background consolidation pass so future occurrences (and, once
  // it completes, this batch's own strays) pick up a canonical name. This
  // runs as a detached subprocess so it never blocks the next incoming
  // file — see run_consolidation_then_reconcile().
  if (had_alias_miss)
    run_consolidation_then_reconcile(results);

  int n_ok  = 0;
  int n_fail = 0;
  array(string) filed_lines   = ({});
  array(string) failure_lines = ({});

  foreach (results, mapping r) {
    if (r->success) {
      n_ok++;
      filed_lines += ({ sprintf("  %04d/%02d  %-20s  %s",
                                r->year, r->month,
                                r->sender || "?",
                                r->classification || "?") });
    } else {
      n_fail++;
      failure_lines += ({ "  " + r->filename +
                          (r->reason ? " — " + r->reason : "") });
    }
  }

  string subject = sprintf("Filer batch report: %d filed, %d failed",
                           n_ok, n_fail);

  String.Buffer body = String.Buffer();
  body->add(sprintf("Batch completed at %s\n\n", ts()[1..<2]));
  body->add(sprintf("Files processed : %d\n", sizeof(results)));
  body->add(sprintf("Successfully filed: %d\n", n_ok));
  body->add(sprintf("Failed           : %d\n\n", n_fail));

  if (sizeof(filed_lines)) {
    body->add("Filed documents:\n");
    body->add("  Year/Mo  Sender                Classification\n");
    body->add("  " + "-"*60 + "\n");
    foreach (filed_lines, string l) { body->add(l + "\n"); }
    body->add("\n");
  }

  if (sizeof(failure_lines)) {
    body->add("Failures:\n");
    foreach (failure_lines, string l) { body->add(l + "\n"); }
    body->add("\n");
  }

  string msg = (string)body;
  log("Sending batch report: %d filed, %d failed", n_ok, n_fail);

  mixed err = catch {
    Protocols.SMTP.Client smtp = Protocols.SMTP.Client(SMTP_SERVER);
    smtp->simple_mail(REPORT_ADDR, subject, REPORT_ADDR, msg);
  };
  if (err)
    log("Failed to send batch report: %s", Error.mkerror(err)->message());
}

// ---------------------------------------------------------------------------
// Post-batch sender consolidation + rename reconciliation
//
// filer.pike deliberately never runs LLM consolidation inline while filing
// a document (see canonicalize_sender()) — that needs the whole corpus for
// context and would add per-file latency/cost. Instead, when a batch filed
// anything under a raw/unaliased sender name, we run the two offline corpus
// tools (extract_corpus.pike, consolidate_senders.pike) as a detached
// background subprocess right after the batch settles, then reload the
// alias table and rename any files *from this batch* whose raw sender name
// just picked up a (possibly different) canonical name — closing the
// "random one-off Chase Card Services" window William was worried about,
// without ever blocking the filing hot path.
// ---------------------------------------------------------------------------

//! Run extract_corpus.pike + consolidate_senders.pike against the live
//! archive in a background thread, then reload sender_aliases.json and
//! reconcile filenames for the files just filed in this batch. Never
//! throws into the caller — all errors are logged and this is best-effort
//! housekeeping, not required for filer.pike's core job.
protected void run_consolidation_then_reconcile(array(mapping) batch_results_snapshot) {
  Thread.Thread(consolidation_worker, batch_results_snapshot);
}

protected void consolidation_worker(array(mapping) batch_results_snapshot) {
  string script_dir = combine_path(__FILE__, "..");
  string corpus_tmp = combine_path(script_dir, ".corpus-consolidate-tmp.json");

  log("Sender consolidation: new/unaliased sender(s) seen this batch — "
      "running extract_corpus.pike + consolidate_senders.pike in the background.");

  mixed err = catch {
    // 1. Extract the current corpus from the live archive.
    array(string) extract_cmd = ({ "pike", "-M", script_dir,
      combine_path(script_dir, "extract_corpus.pike"), config_path });
    Stdio.File extract_out = Stdio.File();
    Process.Process extract_proc = Process.Process(extract_cmd,
      (["stdout": extract_out->pipe(Stdio.PROP_IPC)]));
    string corpus_json = extract_out->read();
    extract_out->close();
    int extract_status = extract_proc->wait();
    if (extract_status) {
      log("Sender consolidation: extract_corpus.pike exited %d, aborting", extract_status);
      return;
    }
    Stdio.write_file(corpus_tmp, corpus_json);

    // 2. Consolidate against the persisted alias table (incremental — only
    //    new cluster keys since last run actually hit the LLM).
    array(string) consolidate_cmd = ({ "pike", "-M", script_dir,
      combine_path(script_dir, "consolidate_senders.pike"),
      config_path, corpus_tmp, "--aliases", aliases_path });
    int consolidate_status = Process.Process(consolidate_cmd)->wait();
    rm(corpus_tmp);
    if (consolidate_status) {
      log("Sender consolidation: consolidate_senders.pike exited %d", consolidate_status);
      return;
    }
  };
  if (err) {
    log("Sender consolidation: background pass failed: %s",
        stringp(err) ? err : Error.mkerror(err)->message());
    if (file_stat(corpus_tmp)) rm(corpus_tmp);
    return;
  }

  // 3. Reload the alias table in-process so future files in this run pick
  //    up any newly-learned aliases immediately.
  mapping(string:string) fresh_aliases = sender_aliases;
  mixed reload_err = catch {
    if (file_stat(aliases_path)) {
      mixed decoded = Standards.JSON.decode(Stdio.read_file(aliases_path));
      if (mappingp(decoded)) fresh_aliases = decoded;
    }
  };
  if (reload_err) {
    log("Sender consolidation: could not reload %s after consolidating: %s",
        aliases_path, Error.mkerror(reload_err)->message());
    return;
  }
  sender_aliases = fresh_aliases;
  log("Sender consolidation: reloaded %d alias(es) from %s", sizeof(sender_aliases), aliases_path);

  // 4. Reconciliation: for each file successfully filed in this batch,
  //    check whether its raw sender's canonical name has changed now that
  //    consolidation has run, and rename the file in place if so.
  int renamed = 0;
  foreach (batch_results_snapshot, mapping r) {
    if (!r->success || !r->dest || !r->sender) continue;
    string key = SenderKey.normalize_key(r->sender);
    string canonical = sender_aliases[key];
    if (!canonical || canonical == r->sender) continue;  // no change

    string dir = combine_path(r->dest, "..");
    string old_base = (r->dest / "/")[-1];
    // old_base looks like "<raw-sender>-<classification>[-<n>].pdf"; the
    // filed sender segment is exactly r->sender (sanitised), so replace
    // just that leading segment rather than re-deriving from scratch.
    string sanitised_old = sanitise(r->sender);
    string sanitised_new = sanitise(canonical);
    if (!has_prefix(old_base, sanitised_old + "-")) continue;  // shouldn't happen
    string new_base = sanitised_new + "-" + old_base[sizeof(sanitised_old) + 1..];
    string new_dest = dir + "/" + new_base;

    if (new_dest == r->dest) continue;
    if (file_stat(new_dest)) {
      log("Sender consolidation: reconciliation skipped, target exists: %s", new_dest);
      continue;
    }
    if (mv(r->dest, new_dest)) {
      log("Sender consolidation: renamed %s -> %s (%s -> %s)",
          old_base, new_base, r->sender, canonical);
      renamed++;
    } else {
      log("Sender consolidation: rename failed for %s", r->dest);
    }
  }
  if (renamed)
    log("Sender consolidation: reconciled %d filename(s) in this batch to canonical sender names.", renamed);
}

// ---------------------------------------------------------------------------
// Per-file pipeline
// ---------------------------------------------------------------------------

//! Process one PDF file through lazy OCR → analysis → filing.
//! OCRs page 1 first; only OCRs remaining pages if page-1 analysis
//! is not high-confidence or is incomplete.
protected void process_file(string pdf_path, object ai) {
  string basename = (pdf_path / "/")[-1];
  log("Processing: %s", basename);

  int pages = count_pages(pdf_path);
  log("OCR: %d page(s) found in %s", pages, basename);

  // Stage 1: OCR and analyze page 1 only.
  string page1_text = ocr_single_page(pdf_path, 0, pages, ai);
  if (!page1_text) {
    log("OCR failed for page 1 of %s — moving to failed/", basename);
    move_file(pdf_path, failed_dir + "/" + basename);
    record_result(([ "filename": basename, "success": 0,
                     "reason": "OCR failed" ]));
    return;
  }
  log("OCR page 1 complete: %d chars", sizeof(page1_text));

  mapping meta = analyse(ai, page1_text);

  // Check if page 1 analysis alone is sufficient.
  int page1_ok = meta &&
    mappingp(meta->filing_date) &&
    meta->filing_date->month && meta->filing_date->year &&
    stringp(meta->sender) && sizeof(meta->sender) &&
    stringp(meta->classification) && sizeof(meta->classification) &&
    meta->confidence == "high";

  if (page1_ok) {
    log("Page 1 analysis sufficient (high confidence) — skipping %d remaining page(s)",
        pages - 1);
  } else {
    // Stage 2: fall back to full document if needed.
    if (pages == 1) {
      // Single-page doc — no remaining pages to fall back to.
      if (!meta) {
        log("Analysis failed for %s — moving to failed/", basename);
        move_file(pdf_path, failed_dir + "/" + basename);
        record_result(([ "filename": basename, "success": 0,
                         "reason": "analysis failed" ]));
        return;
      }
      if (!mappingp(meta->filing_date) ||
          !meta->filing_date->month || !meta->filing_date->year ||
          !stringp(meta->sender) || !sizeof(meta->sender) ||
          !stringp(meta->classification) || !sizeof(meta->classification)) {
        log("Analysis returned incomplete metadata for %s: %s — moving to failed/",
            basename, Standards.JSON.encode(meta));
        move_file(pdf_path, failed_dir + "/" + basename);
        record_result(([ "filename": basename, "success": 0,
                         "reason": "incomplete metadata" ]));
        return;
      }
      // Confidence not "high" but metadata complete — accept it.
      log("Single-page doc: accepting %s confidence result", meta->confidence || "?");
    } else {
      // Multi-page doc — OCR remaining pages and re-analyse.
      string reason = !meta ? "analysis failed" :
                      (meta->confidence != "high" ?
                       sprintf("page 1 confidence: %s", meta->confidence || "unknown") :
                       "incomplete metadata");
      log("Page 1 analysis insufficient (%s) — OCRing remaining %d page(s)",
          reason, pages - 1);

      string rest_text = ocr_remaining_pages(pdf_path, pages, ai);
      if (!rest_text) {
        log("OCR failed for remaining pages of %s — moving to failed/", basename);
        move_file(pdf_path, failed_dir + "/" + basename);
        record_result(([ "filename": basename, "success": 0,
                         "reason": "OCR failed (remaining pages)" ]));
        return;
      }
      log("OCR remaining pages complete: %d chars", sizeof(rest_text));

      string full_text = page1_text + "\n\n" + rest_text;
      meta = analyse(ai, full_text);
      if (!meta) {
        log("Analysis failed for %s — moving to failed/", basename);
        move_file(pdf_path, failed_dir + "/" + basename);
        record_result(([ "filename": basename, "success": 0,
                         "reason": "analysis failed" ]));
        return;
      }

      if (!mappingp(meta->filing_date) ||
          !meta->filing_date->month || !meta->filing_date->year ||
          !stringp(meta->sender) || !sizeof(meta->sender) ||
          !stringp(meta->classification) || !sizeof(meta->classification)) {
        log("Analysis returned incomplete metadata for %s: %s — moving to failed/",
            basename, Standards.JSON.encode(meta));
        move_file(pdf_path, failed_dir + "/" + basename);
        record_result(([ "filename": basename, "success": 0,
                         "reason": "incomplete metadata" ]));
        return;
      }
    }
  }

  log("Metadata: %d/%02d | %s | %s | confidence=%s",
      (int)meta->filing_date->year,
      (int)meta->filing_date->month,
      meta->sender,
      meta->classification,
      meta->confidence || "?");

  // File it.
  string dest = destination_path(meta);
  if (!move_file(pdf_path, dest)) {
    log("Filing failed for %s — moving to failed/", basename);
    if (file_stat(pdf_path))
      move_file(pdf_path, failed_dir + "/" + basename);
    record_result(([ "filename": basename, "success": 0,
                     "reason": "move to output failed" ]));
    return;
  }

  log("Filed: %s → %s", basename, dest[sizeof(output_dir)..]);
  record_result(([ "filename":       basename,
                   "success":        1,
                   "dest":           dest,
                   "sender":         meta->sender,
                   "classification": meta->classification,
                   "year":           (int)meta->filing_date->year,
                   "month":          (int)meta->filing_date->month ]));
}

// ---------------------------------------------------------------------------
// Filesystem monitor
// ---------------------------------------------------------------------------

//! Filesystem.Monitor subclass that triggers the OCR+filing pipeline when
//! a new PDF file appears in the watch directory.
//!
//! - file_created fires as soon as the filesystem reports the new entry.
//!   For files copied in one shot this is sufficient.
//! - stable_data_change fires once a file that was being written has stopped
//!   changing, providing a natural settle for slow copies or downloads.
//!   We process whichever event arrives first; in_flight prevents double runs.
class PDFMonitor {
  inherit Filesystem.Monitor.basic;

  protected object ai;

  void create(object ai) {
    this::ai = ai;
    ::create(0, 0, 0);
  }

  //! Called when a new file appears. Triggers processing for .pdf files
  //! that are direct children of watch_dir only.
  //! Only processes immediately if the file already has content — i.e. it
  //! arrived atomically via mv/rename. Files arriving via cp start at 0 bytes
  //! and will be handled by stable_data_change once the copy completes.
  void file_created(string path, Stdio.Stat st) {
    if (!_is_inbox_pdf(path)) return;
    if (st && st->size > 0) {
      // File arrived atomically (e.g. via mv) — process immediately.
      _trigger(path);
    } else {
      // File entry exists but is still being written (e.g. cp in progress).
      // Poll every 2 seconds until the size stabilises, then process.
      _poll_until_stable(path, 0, 10);
    }
  }

  //! Called when a file that was changing has stabilised.
  //! Handles PDFs that arrive via slow copies or network transfers.
  void stable_data_change(string path, Stdio.Stat st) {
    if (!_is_inbox_pdf(path)) return;
    _trigger(path);
  }

  //! Poll path every 2 s until its size stops changing, then trigger.
  //! Gives up after max_attempts polls (default 10 = 20 s).
  protected void _poll_until_stable(string path, int last_size,
                                    int attempts_left) {
    if (attempts_left <= 0) {
      log("Gave up waiting for %s to finish writing", (path/"/")[-1]);
      return;
    }
    call_out(lambda() {
      // Guard here too: multiple polls may have been queued before any
      // one of them fires; only the first one that sees a stable size wins.
      string basename = (path / "/")[-1];
      if (in_flight[basename]) return;
      Stdio.Stat st = file_stat(path);
      if (!st) return;  // file disappeared
      if (st->size > 0 && st->size == last_size) {
        _trigger(path);
      } else {
        _poll_until_stable(path, st->size, attempts_left - 1);
      }
    }, 2.0);
  }

  //! Returns 1 if path is a .pdf file sitting directly in watch_dir
  //! (not inside processed/, failed/, or any other subdirectory).
  protected int _is_inbox_pdf(string path) {
    if (!has_suffix(lower_case(path), ".pdf")) return 0;
    // Parent directory must be exactly watch_dir.
    string parent = (path / "/")[..<1] * "/";
    return parent == watch_dir;
  }

  protected void _trigger(string path) {
    string basename = (path / "/")[-1];
    if (in_flight[basename]) return;   // already queued or processing
    in_flight[basename] = 1;
    object key = queue_mutex->lock();
    work_queue->put(path);
    log("Queued: %s (queue depth now %d)", basename, sizeof(work_queue));
    queue_cond->signal();
    destruct(key);
  }
}

// ---------------------------------------------------------------------------
// Worker thread — drains work_queue one item at a time
// ---------------------------------------------------------------------------

//! Runs in a dedicated thread. Blocks on queue_cond when the queue is empty,
//! then processes one PDF at a time so the OCR endpoint is never overloaded.
protected void run_worker(object ai) {
  object key = queue_mutex->lock();
  while (1) {
    while (work_queue->is_empty())
      queue_cond->wait(key);

    string path = work_queue->get();
    destruct(key);

    string basename = (path / "/")[-1];
    mixed err = catch { process_file(path, ai); };
    if (err)
      log("Unhandled error processing %s: %s",
          basename, Error.mkerror(err)->message());
    in_flight[basename] = 0;

    key = queue_mutex->lock();
  }
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, array(string) argv) {
  config_path = Config.resolve_path(argc >= 2 ? argv[1] : 0);
  mapping cfg;
  mixed cfg_err = catch { cfg = Config.load(config_path); };
  if (cfg_err) {
    werror("%s", stringp(cfg_err) ? cfg_err : Error.mkerror(cfg_err)->message());
    return 1;
  }

  watch_dir  = cfg->watch_dir;
  output_dir = cfg->output_dir;

  API_BASE_URL        = cfg->api->base_url;
  API_TOKEN           = cfg->api->token || "";
  MAGICK              = cfg->magick;
  OCR_MODEL           = cfg->models->ocr;
  ANALYSIS_MODEL      = cfg->models->analysis;
  OCR_DPI             = (int)cfg->ocr->dpi;
  OCR_MAX_TOKENS      = (int)cfg->ocr->max_tokens;
  ANALYSIS_MAX_TOKENS = (int)cfg->analysis->max_tokens;
  SMTP_SERVER         = cfg->smtp->server;
  REPORT_ADDR         = cfg->smtp->report_addr;
  BATCH_IDLE_SECS     = (int)cfg->batch_idle_secs;

  // Load the sender alias table, if one exists yet. Resolved relative to
  // the config file's directory so it travels with a given deployment's
  // config.json rather than depending on the process's cwd.
  aliases_path = cfg->sender_aliases_path;
  if (!aliases_path || !sizeof(aliases_path)) {
    array(string) cfg_parts = config_path / "/";
    string cfg_dir = sizeof(cfg_parts) > 1 ? cfg_parts[..<1] * "/" : ".";
    aliases_path = cfg_dir + "/sender_aliases.json";
  }
  if (file_stat(aliases_path)) {
    mixed aerr = catch {
      mixed decoded = Standards.JSON.decode(Stdio.read_file(aliases_path));
      if (mappingp(decoded)) sender_aliases = decoded;
    };
    if (aerr)
      log("Warning: could not parse %s, filing without sender aliases: %s",
          aliases_path, Error.mkerror(aerr)->message());
    else
      log("Loaded %d sender alias(es) from %s", sizeof(sender_aliases), aliases_path);
  } else {
    log("No sender alias table at %s yet — filing with raw sender names "
        "(run extract_corpus.pike + consolidate_senders.pike to build one).",
        aliases_path);
  }

  // Resolve symlinks so paths match what Filesystem.Monitor delivers.
  watch_dir  = System.resolvepath(watch_dir)  || watch_dir;
  output_dir = System.resolvepath(output_dir) || output_dir;

  // Validate directories.
  if (!file_stat(watch_dir) || !file_stat(watch_dir)->isdir) {
    werror("Error: watch directory does not exist: %s\n", watch_dir);
    return 1;
  }

  if (!file_stat(output_dir)) {
    if (!ensure_dir(output_dir)) {
      werror("Error: could not create output directory: %s\n", output_dir);
      return 1;
    }
  }

  // Create processed/ and failed/ inside the watch directory.
  processed_dir = watch_dir + "/processed";
  failed_dir    = watch_dir + "/failed";
  if (!file_stat(processed_dir)) mkdir(processed_dir);
  if (!file_stat(failed_dir))    mkdir(failed_dir);

  int found_connectable_host = 0;
  Standards.URI u = Standards.URI(API_BASE_URL);
  array x = System.gethostbyname(u->host);
  if(!x) {
     log("Unable to find hostname " + u->host + ", quitting");
     exit(1);
  }

  foreach(x[1];; string addr) {
     u->host = addr;
     mixed r;
     if(catch(r = Protocols.HTTP.get_url(u)))
       log("Unable to connect to api host " + u->host);  
     else if(r) {
        found_connectable_host = 1;
        break;
     }
  }

  if(!found_connectable_host) {
    log("Unable to connect to API at " + u + ", exiting\n"); 
    exit(1);
  }

  object ai = OpenAI.Client(API_TOKEN, u);

  // Start the single worker thread that serialises all OCR/analysis work.
  Thread.Thread(run_worker, ai);

  log("Filer started.");
  log("  Watch dir:  %s", watch_dir);
  log("  Output dir: %s", output_dir);
  log("  Processed:  %s", processed_dir);
  log("  Failed:     %s", failed_dir);

  // Set up the monitor. Passing 0 as the second argument to monitor() means
  // "don't recurse into subdirectories" — we only watch the top level of
  // watch_dir so processed/ and failed/ don't re-trigger processing.
  object mon = PDFMonitor(ai);
  mon->monitor(watch_dir, 0);
  mon->set_nonblocking();
  mon->set_backend(0);

  log("Watching for new PDF files (Filesystem.Monitor).");

  return -1;  // enter backend event loop
}
