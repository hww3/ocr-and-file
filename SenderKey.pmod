//! Shared sender-name normalization key, used by both extract_corpus.pike
//! (to build clusters) and filer.pike (to look up sender_aliases.json
//! entries at filing time). Keeping this in one place avoids the two call
//! sites drifting apart, the same class of bug fixed for the API
//! endpoints in filer.pike/analyze.pike.
//!
//! IMPORTANT: if this function's behavior changes, existing
//! sender_aliases.json keys (produced by extract_corpus.pike against past
//! runs) may no longer match. Re-run extract_corpus.pike +
//! consolidate_senders.pike after a change here to regenerate the alias
//! table with the new key scheme.

//! Lowercase, strip common corporate suffixes and punctuation, collapse
//! whitespace. Used only as a clustering/lookup key — original strings are
//! preserved elsewhere for display.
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
