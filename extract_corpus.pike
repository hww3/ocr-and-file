#!/usr/bin/env pike
//! Corpus extraction tool: walks a filed document archive (the output_dir
//! produced by filer.pike, e.g. .../FilingCabinet/<year>/<month>/*.pdf) and
//! extracts sender + classification strings from filenames, to seed a
//! fuzzy-matching / normalization pool.
//!
//! Filename format expected (see filer.pike destination_path()):
//!   <Sender>-<classification>.pdf
//!   <Sender>-<classification>-<n>.pdf   (n = numeric de-dupe suffix)
//!
//! Usage:
//!   pike -M. extract_corpus.pike <config.json>
//!   pike -M. extract_corpus.pike --dir /path/to/FilingCabinet
//!
//! Output: a JSON report on stdout with:
//!   - raw_senders:    every distinct sender string seen, with counts
//!   - clusters:       senders grouped by normalized/fuzzy-matched key,
//!                      sorted by cluster size descending
//!   - classifications: every distinct classification string, with counts
//!
//! This is a read-only analysis tool — it does not modify the archive or
//! filer.pike's config. Intended as the first step toward a sender
//! fingerprint pool used for low-confidence-analysis fallback matching.

// ---------------------------------------------------------------------------
// Filename parsing
// ---------------------------------------------------------------------------

//! Parse "<Sender>-<classification>[-<n>].pdf" into ({ sender, classification }).
//! Returns 0 if the filename doesn't look like a filer.pike product (no
//! recognizable "-" separator, or empty parts).
//!
//! Ambiguity note: both sender and classification may themselves contain
//! "-" or "&" (e.g. "AT&T", "Charles Schwab & Co., Inc."). We resolve this
//! by taking the LAST "-" in the basename as the sender/classification
//! split point, then stripping a trailing "-<digits>" de-dupe suffix from
//! the classification if present. This matches how filer.pike constructs
//! the name (sanitise(sender) + "-" + sanitise(classification) [+ "-n"]),
//! since classification labels are short controlled-vocabulary strings
//! ("credit card statement", "utility bill", etc.) that don't themselves
//! contain " - " sequences in practice, while sender names sometimes do
//! contain plain "-" (rare, but the last-hyphen heuristic still works
//! because classifications are always the final segment).
array(string)|int(0..0) parse_filename(string basename) {
  if (!has_suffix(lower_case(basename), ".pdf")) return 0;
  string stem = basename[..<4];  // strip ".pdf"

  // Strip a trailing "-<digits>" de-dupe suffix, e.g. "...-credit card statement-1".
  Regexp.SimpleRegexp dedupe_re = Regexp.SimpleRegexp("^(.*)-[0-9]+$");
  array(string) m = dedupe_re->split(stem);
  if (m) stem = m[0];

  int split_at = search(reverse(stem), "-");
  if (split_at < 0) return 0;
  split_at = sizeof(stem) - split_at - 1;

  string sender = String.trim_all_whites(stem[..split_at-1]);
  string classification = String.trim_all_whites(stem[split_at+1..]);

  if (!sizeof(sender) || !sizeof(classification)) return 0;
  return ({ sender, classification });
}

// ---------------------------------------------------------------------------
// Normalization (cheap first pass — collapses obvious punctuation/casing
// variants before fuzzy clustering takes over for the rest)
// ---------------------------------------------------------------------------

//! Lowercase, strip common corporate suffixes and punctuation, collapse
//! whitespace. Used only as the clustering key — original strings (with
//! counts) are preserved in the output for review.
string normalize_key(string s) {
  string k = lower_case(s);

  // Strip common legal/corporate suffixes and connector words.
  array(string) strip_terms = ({
    ", inc.", ", inc", " inc.", " inc",
    ", llc.", ", llc", " llc.", " llc",
    ", co.", ", co", " co.", " co",
    " & co.", " & co", " and co.", " and co",
    ", ltd.", ", ltd", " ltd.", " ltd",
    " corporation", " corp.", " corp",
    " company", " services", " servicing",
  });
  foreach (strip_terms, string term) {
    k = replace(k, term, "");
  }

  // Strip remaining punctuation, collapse whitespace.
  k = Regexp.SimpleRegexp("[.,&]")->replace(k, " ");
  while (search(k, "  ") >= 0) k = replace(k, "  ", " ");
  return String.trim_all_whites(k);
}

// ---------------------------------------------------------------------------
// Fuzzy clustering
// ---------------------------------------------------------------------------

//! Levenshtein edit distance between two strings.
int edit_distance(string a, string b) {
  int la = sizeof(a), lb = sizeof(b);
  array(int) prev = allocate(lb + 1);
  array(int) cur  = allocate(lb + 1);
  for (int j = 0; j <= lb; j++) prev[j] = j;

  for (int i = 1; i <= la; i++) {
    cur[0] = i;
    for (int j = 1; j <= lb; j++) {
      int cost = (a[i-1] == b[j-1]) ? 0 : 1;
      cur[j] = min(prev[j] + 1, cur[j-1] + 1, prev[j-1] + cost);
    }
    array(int) tmp = prev;
    prev = cur;
    cur = tmp;
  }
  return prev[lb];
}

//! Cluster normalized keys that are within a small edit-distance threshold
//! of each other (relative to string length, so short names need near-exact
//! matches and long names tolerate more character drift). This is a cheap
//! greedy single-linkage clustering — fine for the corpus sizes involved
//! here (tens to low hundreds of distinct sender strings).
//!
//! Returns an array of clusters, each a mapping:
//!   { "key": <representative normalized key>,
//!     "variants": ({ ({ original_string, count }), ... }),
//!     "total": <sum of counts> }
array(mapping) cluster_senders(mapping(string:int) sender_counts) {
  // Group raw strings by normalized key first (cheap, exact).
  mapping(string:mapping(string:int)) by_key = ([]);
  foreach (sender_counts; string raw; int count) {
    string key = normalize_key(raw);
    if (!by_key[key]) by_key[key] = ([]);
    by_key[key][raw] = count;
  }

  array(string) keys = indices(by_key);
  multiset(int) merged = (<>);
  array(array(int)) groups = ({});

  for (int i = 0; i < sizeof(keys); i++) {
    if (merged[i]) continue;
    array(int) group = ({ i });
    merged[i] = 1;
    for (int j = i + 1; j < sizeof(keys); j++) {
      if (merged[j]) continue;
      int max_len = max(sizeof(keys[i]), sizeof(keys[j]));
      if (!max_len) continue;
      int dist = edit_distance(keys[i], keys[j]);
      // Allow ~20% character drift, but short strings (e.g. 3-letter
      // acronyms like "UPS"/"IRS") get near-zero tolerance — a single
      // character difference there is almost always a different entity,
      // not a spelling/OCR variant. Longer names can tolerate more
      // absolute drift (extra words, punctuation, "& Co." suffixes).
      int threshold;
      if (max_len <= 5)
        threshold = 0;
      else if (max_len <= 10)
        threshold = 1;
      else
        threshold = max_len / 5;
      if (dist <= threshold) {
        group += ({ j });
        merged[j] = 1;
      }
    }
    groups += ({ group });
  }

  array(mapping) clusters = ({});
  foreach (groups, array(int) group) {
    mapping(string:int) variants = ([]);
    foreach (group, int idx) {
      foreach (by_key[keys[idx]]; string raw; int count) {
        variants[raw] = (variants[raw] || 0) + count;
      }
    }
    int total = `+(@values(variants));
    // Representative key: the most common raw variant's normalized form.
    array(string) by_count = Array.sort_array(indices(variants),
      lambda(string a, string b) { return variants[b] - variants[a]; });
    clusters += ({ ([
      "key":      normalize_key(by_count[0]),
      "canonical_guess": by_count[0],
      "variants": Array.map(by_count, lambda(string v) {
                    return ([ "text": v, "count": variants[v] ]);
                  }),
      "total":    total,
    ]) });
  }

  clusters = Array.sort_array(clusters,
    lambda(mapping a, mapping b) { return b->total - a->total; });
  return clusters;
}

// ---------------------------------------------------------------------------
// Directory walk
// ---------------------------------------------------------------------------

//! Recursively collect all .pdf basenames under root (year/month subdirs).
array(string) find_pdfs(string root) {
  array(string) result = ({});
  array(string) entries = get_dir(root);
  if (!entries) return result;

  foreach (entries, string entry) {
    string full = root + "/" + entry;
    Stdio.Stat st = file_stat(full);
    if (!st) continue;
    if (st->isdir) {
      result += find_pdfs(full);
    } else if (has_suffix(lower_case(entry), ".pdf")) {
      result += ({ entry });
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, array(string) argv) {
  string output_dir;

  if (argc >= 3 && argv[1] == "--dir") {
    output_dir = argv[2];
  } else if (argc >= 2) {
    mapping cfg;
    mixed err = catch { cfg = Config.load(argv[1]); };
    if (err) {
      werror("Error: %s", stringp(err) ? err : Error.mkerror(err)->message());
      return 1;
    }
    output_dir = cfg->output_dir;
  } else {
    werror("Usage: pike -M. extract_corpus.pike <config.json>\n"
           "       pike -M. extract_corpus.pike --dir /path/to/FilingCabinet\n");
    return 1;
  }

  if (!file_stat(output_dir) || !file_stat(output_dir)->isdir) {
    werror("Error: not a directory: %s\n", output_dir);
    return 1;
  }

  werror("Scanning %s ...\n", output_dir);
  array(string) basenames = find_pdfs(output_dir);
  werror("Found %d PDF file(s).\n", sizeof(basenames));

  mapping(string:int) sender_counts = ([]);
  mapping(string:int) class_counts  = ([]);
  int unparsed = 0;

  foreach (basenames, string basename) {
    array(string)|int(0..0) parsed = parse_filename(basename);
    if (!parsed) {
      unparsed++;
      continue;
    }
    [string sender, string classification] = parsed;
    sender_counts[sender] = (sender_counts[sender] || 0) + 1;
    class_counts[classification] = (class_counts[classification] || 0) + 1;
  }

  if (unparsed)
    werror("Warning: %d filename(s) did not match the expected pattern "
           "and were skipped.\n", unparsed);

  werror("Distinct raw sender strings: %d\n", sizeof(sender_counts));

  array(mapping) clusters = cluster_senders(sender_counts);
  werror("Clustered into %d candidate canonical sender(s).\n", sizeof(clusters));

  mapping report = ([
    "output_dir": output_dir,
    "total_files": sizeof(basenames),
    "unparsed_files": unparsed,
    "distinct_raw_senders": sizeof(sender_counts),
    "sender_clusters": clusters,
    "classifications": Array.sort_array(
      Array.map(indices(class_counts), lambda(string c) {
        return ([ "text": c, "count": class_counts[c] ]);
      }),
      lambda(mapping a, mapping b) { return b->count - a->count; }),
  ]);

  write("%s\n", Standards.JSON.encode(report, Standards.JSON.HUMAN_READABLE));
  return 0;
}
