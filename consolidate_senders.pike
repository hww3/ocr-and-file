#!/usr/bin/env pike
//! Sender consolidation tool: takes the JSON report produced by
//! extract_corpus.pike and asks an LLM to group cluster representatives
//! that refer to the same real-world organization but don't share enough
//! spelling similarity for edit-distance clustering to catch — e.g.
//! "Pentagon Federal Credit Union" / "PENFED CREDIT UNION" / "PenFed" are
//! the same entity but are nowhere near each other in edit distance.
//!
//! This is a deliberate second, separate pass from extract_corpus.pike's
//! string-similarity clustering:
//!   1. extract_corpus.pike  — cheap, deterministic, spelling/punctuation
//!      variants only (no LLM, no "world knowledge" needed).
//!   2. consolidate_senders.pike (this file) — semantic/abbreviation
//!      aliasing, needs an LLM because it requires actually knowing that
//!      "PenFed" is short for "Pentagon Federal Credit Union".
//!
//! Incremental design: results are persisted to an alias table
//! (sender_aliases.json by default) keyed by the extract_corpus.pike
//! cluster key. On each run, only cluster keys NOT already present in the
//! alias table are sent to the LLM — so re-running after the corpus grows
//! costs one LLM call for the new senders only, not the whole set.
//!
//! Usage:
//!   pike -M. extract_corpus.pike <config.json> > corpus.json
//!   pike -M. consolidate_senders.pike <config.json> corpus.json
//!
//! Output: writes/updates sender_aliases.json (or --aliases path) and
//! prints a summary to stderr. The alias file format:
//! @code
//! {
//!   "charles schwab": "Charles Schwab",
//!   "pentagon federal credit union": "PenFed",
//!   "penfed credit union": "PenFed",
//!   "penfed": "PenFed",
//!   ...
//! }
//! @endcode
//! i.e. a flat map from every known extract_corpus.pike cluster key to its
//! consolidated canonical display name. Multiple keys may map to the same
//! canonical name (that's the whole point).

protected constant SYSTEM_PROMPT =
  "You are helping consolidate a list of company/organization names that "
  "appear on financial documents (bank statements, utility bills, "
  "insurance, etc). Some of the names refer to the SAME real-world "
  "organization despite looking textually different — abbreviations, "
  "former names, parent/subsidiary/brand relationships, or informal vs. "
  "legal names. Examples: \"PenFed\" and \"Pentagon Federal Credit Union\" "
  "are the same; \"UGI\" and \"UGI Utilities, Inc.\" are the same.\n"
  "\n"
  "Only group names you are genuinely confident refer to the same "
  "organization. Do NOT group names just because they are in the same "
  "industry (e.g. do not group two different insurance companies just "
  "because both are insurance companies). When in doubt, leave a name in "
  "its own group of one.\n"
  "\n"
  "Input is a JSON array of strings. Return a JSON object with a single "
  "field \"groups\": an array of arrays, where each inner array lists the "
  "input strings that belong to one organization, and the group's "
  "canonical short name is the FIRST element of that inner array (pick "
  "the most natural short/common form as the first element, e.g. "
  "\"PenFed\" not \"Pentagon Federal Credit Union\"). Every input string "
  "must appear in exactly one group. Return only the JSON object, no "
  "explanation, no markdown fences.";

protected constant MAX_TOKENS = 2048;

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, array(string) argv) {
  array(string) pos_args = ({});
  string aliases_path = "sender_aliases.json";

  for (int i = 1; i < argc; i++) {
    if (argv[i] == "--aliases" && i + 1 < argc) {
      aliases_path = argv[++i];
    } else {
      pos_args += ({ argv[i] });
    }
  }

  if (sizeof(pos_args) < 2) {
    werror("Usage: pike -M. consolidate_senders.pike <config.json> "
           "<corpus.json> [--aliases path.json]\n"
           "  <corpus.json> is the output of extract_corpus.pike.\n");
    return 1;
  }

  string config_path = pos_args[0];
  string corpus_path = pos_args[1];

  mapping cfg;
  mixed err = catch { cfg = Config.load(config_path); };
  if (err) {
    werror("Error: %s", stringp(err) ? err : Error.mkerror(err)->message());
    return 1;
  }

  if (!file_stat(corpus_path)) {
    werror("Error: corpus file not found: %s\n", corpus_path);
    return 1;
  }
  mixed corpus;
  mixed cerr = catch { corpus = Standards.JSON.decode(Stdio.read_file(corpus_path)); };
  if (cerr || !mappingp(corpus) || !arrayp(corpus->sender_clusters)) {
    werror("Error: %s is not a valid extract_corpus.pike report\n", corpus_path);
    return 1;
  }

  // Cluster keys → canonical_guess, taken straight from extract_corpus.pike
  // output. These are the representatives we ask the LLM to reason about.
  mapping(string:string) cluster_reps = ([]);
  foreach (corpus->sender_clusters, mapping cluster) {
    cluster_reps[cluster->key] = cluster->canonical_guess;
  }

  // Load existing alias table, if any.
  mapping(string:string) aliases = ([]);
  if (file_stat(aliases_path)) {
    mixed aerr = catch { aliases = Standards.JSON.decode(Stdio.read_file(aliases_path)); };
    if (aerr || !mappingp(aliases)) {
      werror("Warning: could not parse existing %s, starting fresh.\n", aliases_path);
      aliases = ([]);
    }
  }

  // Only ask the LLM about cluster keys we haven't already resolved.
  array(string) new_keys = ({});
  foreach (indices(cluster_reps), string key) {
    if (!aliases[key]) new_keys += ({ key });
  }

  if (!sizeof(new_keys)) {
    werror("No new sender clusters since last run — %s is already up to date "
           "(%d known).\n", aliases_path, sizeof(aliases));
    return 0;
  }

  werror("%d known sender cluster(s), %d new — consolidating with %s ...\n",
         sizeof(cluster_reps) - sizeof(new_keys), sizeof(new_keys),
         cfg->models->analysis);

  array(string) new_reps = Array.map(new_keys, lambda(string k) { return cluster_reps[k]; });

  object ai = OpenAI.Client(cfg->api->token || "", cfg->api->base_url);

  mixed groups;
  mixed llm_err = catch { groups = call_consolidate(ai, cfg, new_reps); };
  if (llm_err || !groups) {
    werror("Error: consolidation call failed: %s\n",
           llm_err ? Error.mkerror(llm_err)->message() : "no result");
    return 2;
  }

  // Map each grouped representative string back to its cluster key, and
  // record the canonical name for every key in the group.
  mapping(string:string) rep_to_key = ([]);
  foreach (cluster_reps; string key; string rep) rep_to_key[rep] = key;

  int groups_applied = 0;
  int names_unmatched = 0;
  foreach (groups, array(string) group) {
    if (!sizeof(group)) continue;
    string canonical = group[0];
    foreach (group, string rep) {
      string key = rep_to_key[rep];
      if (!key) {
        // Model altered/misquoted a string instead of returning it verbatim.
        werror("Warning: model returned unrecognized name %O — skipping.\n", rep);
        names_unmatched++;
        continue;
      }
      aliases[key] = canonical;
    }
    groups_applied++;
  }

  Stdio.write_file(aliases_path, Standards.JSON.encode(aliases, Standards.JSON.HUMAN_READABLE) + "\n");

  werror("Applied %d group(s) covering %d sender(s)%s.\n",
         groups_applied, sizeof(new_keys),
         names_unmatched ? sprintf(" (%d name(s) unmatched)", names_unmatched) : "");
  werror("Wrote %s (%d total known senders).\n", aliases_path, sizeof(aliases));

  // Print a human-readable summary of what got consolidated (groups of >1
  // are the interesting ones — single-element groups are just "no match").
  int interesting = 0;
  foreach (groups, array(string) group) {
    if (sizeof(group) > 1) {
      interesting++;
      werror("  %s  <=  %s\n", group[0], group[1..] * ", ");
    }
  }
  if (!interesting)
    werror("  (no multi-name consolidations found in this batch)\n");

  return 0;
}

// ---------------------------------------------------------------------------
// Model call
// ---------------------------------------------------------------------------

//! Send the candidate name list to the LLM and return the parsed "groups"
//! array, or throws on failure.
array(array(string)) call_consolidate(object ai, mapping cfg, array(string) names) {
  string input_json = Standards.JSON.encode(names);

  OpenAI.ChatCompletion result = ai->chat->complete()
    ->model(cfg->models->analysis)
    ->max_tokens(cfg->analysis->max_tokens || MAX_TOKENS)
    ->response_format("json_object")
    ->system(SYSTEM_PROMPT)
    ->user(input_json)
    ->send();

  string content = result->first_content();

  mixed parsed;
  mixed json_err = catch { parsed = Standards.JSON.decode(content); };
  if (json_err)
    throw(sprintf("model returned invalid JSON (%s). Raw response:\n%s\n",
                  Error.mkerror(json_err)->message() - "\n", content));

  if (!mappingp(parsed) || !arrayp(parsed->groups))
    throw(sprintf("model did not return a valid {\"groups\": [...]} object. "
                  "Raw response:\n%s\n", content));

  array(array(string)) groups = ({});
  foreach (parsed->groups, mixed group) {
    if (!arrayp(group) || !sizeof(group)) continue;
    array(string) clean = ({});
    foreach (group, mixed item) {
      if (stringp(item)) clean += ({ item });
    }
    if (sizeof(clean)) groups += ({ clean });
  }

  return groups;
}
